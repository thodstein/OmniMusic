// Smart playlist rules: serialization, validation and local evaluation over the
// library tracks, per-track features (BPM/Camelot/energy), favorites and play history.
import 'dart:convert';

import '../../src/rust/api.dart' as rust;

/// Window used by the boolean `played_recently` rule field.
const int kPlayedRecentlyWindowDays = 14;

enum SmartFieldKind { text, number, boolean }

enum SmartRuleField {
  title('title', 'Название', SmartFieldKind.text),
  artist('artist', 'Исполнитель', SmartFieldKind.text),
  album('album', 'Альбом', SmartFieldKind.text),
  year('year', 'Год', SmartFieldKind.number),
  bpm('bpm', 'BPM', SmartFieldKind.number),
  camelot('camelot', 'Camelot', SmartFieldKind.text),
  energy('energy', 'Энергия (0–1)', SmartFieldKind.number),
  explicit('explicit', 'Explicit', SmartFieldKind.boolean),
  durationMs('duration_ms', 'Длительность (мс)', SmartFieldKind.number),
  favorite('favorite', 'В избранном', SmartFieldKind.boolean),
  playedRecently(
    'played_recently',
    'Прослушан за 14 дней',
    SmartFieldKind.boolean,
  );

  const SmartRuleField(this.wire, this.label, this.kind);

  /// Stable identifier used in the persisted rules JSON.
  final String wire;
  final String label;
  final SmartFieldKind kind;

  static SmartRuleField? fromWire(String wire) {
    for (final field in values) {
      if (field.wire == wire) return field;
    }
    return null;
  }

  /// Operators accepted by this field.
  List<SmartOperator> get operators => switch (kind) {
    SmartFieldKind.text => const [
      SmartOperator.contains,
      SmartOperator.notContains,
      SmartOperator.equals,
    ],
    SmartFieldKind.number => const [
      SmartOperator.equals,
      SmartOperator.greaterThan,
      SmartOperator.lessThan,
      SmartOperator.between,
    ],
    SmartFieldKind.boolean => const [SmartOperator.equals],
  };
}

enum SmartOperator {
  contains('contains', 'содержит'),
  notContains('not_contains', 'не содержит'),
  equals('equals', 'равно'),
  greaterThan('greater_than', 'больше'),
  lessThan('less_than', 'меньше'),
  between('between', 'между');

  const SmartOperator(this.wire, this.label);

  final String wire;
  final String label;

  static SmartOperator? fromWire(String wire) {
    for (final op in values) {
      if (op.wire == wire) return op;
    }
    return null;
  }
}

/// Format of a persisted `playlists.smart_rules_json` payload.
enum SmartRulesFormat {
  /// No rules stored (`null` / empty string).
  empty,

  /// Schema v1 ruleset: JSON object with `schema_version` and/or a `rules` list.
  v1,

  /// Legacy Wave ruleset (`wave_engine::SmartPlaylistRules` JSON).
  legacy,

  /// Not a JSON object at all.
  malformed,
}

/// Classifies persisted smart playlist JSON without decoding rules.
///
/// Any object carrying `schema_version` (even an unsupported future version) or a `rules` list
/// is routed to the strict v1 decoder so it fails loudly instead of silently falling back to
/// "match everything" legacy semantics.
SmartRulesFormat classifySmartRulesJson(String? raw) {
  if (raw == null || raw.trim().isEmpty) return SmartRulesFormat.empty;
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return SmartRulesFormat.malformed;
  }
  if (decoded is! Map) return SmartRulesFormat.malformed;
  final map = decoded.cast<String, dynamic>();
  if (map.containsKey('schema_version') || map['rules'] is List) {
    return SmartRulesFormat.v1;
  }
  return SmartRulesFormat.legacy;
}

/// Whether [raw] is a v1-style ruleset JSON (not empty, not legacy, not malformed).
bool isRulesetV1Json(String? raw) =>
    classifySmartRulesJson(raw) == SmartRulesFormat.v1;

enum SmartMatch {
  all('all', 'Все правила (И)'),
  any('any', 'Любое правило (ИЛИ)');

  const SmartMatch(this.wire, this.label);

  final String wire;
  final String label;

  static SmartMatch fromWire(String? wire) =>
      wire == 'any' ? SmartMatch.any : SmartMatch.all;
}

String _valueToString(Object? raw) {
  if (raw == null) return '';
  if (raw is bool) return raw ? 'true' : 'false';
  if (raw is num) return raw.toString();
  return raw.toString().trim();
}

/// One condition of a smart playlist. [value] is always stored as a string; numbers are parsed
/// when the rule is validated/evaluated and booleans are `'true'`/`'false'`.
class SmartRule {
  const SmartRule({
    required this.field,
    required this.operator,
    this.value = '',
    this.value2 = '',
  });

  final SmartRuleField field;
  final SmartOperator operator;
  final String value;
  final String value2;

  bool get usesSecondValue => operator == SmartOperator.between;

  SmartRule copyWith({
    SmartRuleField? field,
    SmartOperator? operator,
    String? value,
    String? value2,
  }) => SmartRule(
    field: field ?? this.field,
    operator: operator ?? this.operator,
    value: value ?? this.value,
    value2: value2 ?? this.value2,
  );

  Map<String, dynamic> toJson() => {
    'field': field.wire,
    'operator': operator.wire,
    'value': value,
    if (usesSecondValue) 'value2': value2,
  };

  static SmartRule fromJson(Map<String, dynamic> json) {
    final field = SmartRuleField.fromWire((json['field'] ?? '').toString());
    if (field == null) {
      throw FormatException('Неизвестное поле правила: ${json['field']}');
    }
    final operator = SmartOperator.fromWire(
      (json['operator'] ?? '').toString(),
    );
    if (operator == null) {
      throw FormatException(
        'Неизвестный оператор правила: ${json['operator']}',
      );
    }
    return SmartRule(
      field: field,
      operator: operator,
      value: _valueToString(json['value']),
      value2: _valueToString(json['value2']),
    );
  }
}

/// Validates one rule; returns a Russian error message or `null` when the rule is valid.
String? validateSmartRule(SmartRule rule, {int index = 0}) {
  final prefix = 'Правило ${index + 1}';
  if (!rule.field.operators.contains(rule.operator)) {
    return '$prefix: оператор «${rule.operator.label}» недопустим для поля «${rule.field.label}»';
  }
  final value = rule.value.trim();
  switch (rule.field.kind) {
    case SmartFieldKind.text:
      if (value.isEmpty) return '$prefix: укажите значение';
      return null;
    case SmartFieldKind.number:
      final first = double.tryParse(value);
      if (first == null || first.isNaN || first.isInfinite) {
        return '$prefix: значение «${rule.value}» должно быть числом';
      }
      if (rule.operator == SmartOperator.between) {
        final second = double.tryParse(rule.value2.trim());
        if (second == null || second.isNaN || second.isInfinite) {
          return '$prefix: второе значение «${rule.value2}» должно быть числом';
        }
        if (first > second) {
          return '$prefix: верхняя граница меньше нижней';
        }
      }
      return null;
    case SmartFieldKind.boolean:
      if (value != 'true' && value != 'false') {
        return '$prefix: значение должно быть true или false';
      }
      return null;
  }
}

/// Smart playlist ruleset persisted in `playlists.smart_rules_json`.
///
/// JSON shape: `{"schema_version":1,"match":"all"|"any","rules":[...]}`.
class SmartRuleset {
  const SmartRuleset({this.match = SmartMatch.all, this.rules = const []});

  static const int schemaVersion = 1;
  static const int maxRules = 20;

  final SmartMatch match;
  final List<SmartRule> rules;

  bool get isEmpty => rules.isEmpty;

  SmartRuleset copyWith({SmartMatch? match, List<SmartRule>? rules}) =>
      SmartRuleset(match: match ?? this.match, rules: rules ?? this.rules);

  SmartRuleset addRule(SmartRule rule) =>
      SmartRuleset(match: match, rules: [...rules, rule]);

  SmartRuleset removeRuleAt(int index) {
    if (index < 0 || index >= rules.length) return this;
    final next = [...rules]..removeAt(index);
    return SmartRuleset(match: match, rules: next);
  }

  SmartRuleset replaceRuleAt(int index, SmartRule rule) {
    if (index < 0 || index >= rules.length) return this;
    final next = [...rules];
    next[index] = rule;
    return SmartRuleset(match: match, rules: next);
  }

  Map<String, dynamic> toJson() => {
    'schema_version': schemaVersion,
    'match': match.wire,
    'rules': [for (final rule in rules) rule.toJson()],
  };

  String encode() => jsonEncode(toJson());

  /// Rules that pass validation on their own (used for live preview while editing).
  List<SmartRule> get validRules {
    final result = <SmartRule>[];
    for (var i = 0; i < rules.length && i < maxRules; i++) {
      if (validateSmartRule(rules[i], index: i) == null) result.add(rules[i]);
    }
    return result;
  }

  /// Validation errors of the entire ruleset; empty list means valid.
  List<String> validate() {
    final errors = <String>[];
    if (rules.length > maxRules) {
      errors.add('Слишком много правил: ${rules.length} (максимум $maxRules)');
      return errors;
    }
    for (var i = 0; i < rules.length; i++) {
      final error = validateSmartRule(rules[i], index: i);
      if (error != null) errors.add(error);
    }
    return errors;
  }

  /// Tolerant decode: empty, legacy or corrupt payloads yield an empty ruleset instead of
  /// throwing (the editor surfaces the validation state separately).
  static SmartRuleset decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const SmartRuleset();
    try {
      return decodeStrict(raw);
    } on FormatException {
      return const SmartRuleset();
    }
  }

  /// Returns the decoded ruleset for v1 JSON, or `null` when the payload is not v1 or invalid.
  static SmartRuleset? tryDecodeStrict(String? raw) {
    if (!isRulesetV1Json(raw)) return null;
    try {
      return decodeStrict(raw!);
    } on FormatException {
      return null;
    }
  }

  /// Strict decode used before persisting rules; throws [FormatException] on invalid payloads.
  static SmartRuleset decodeStrict(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const SmartRuleset();
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException {
      throw const FormatException('Правила не являются корректным JSON');
    }
    if (decoded is! Map) {
      throw const FormatException('Ожидался JSON-объект правил');
    }
    final map = decoded.cast<String, dynamic>();
    final version = map['schema_version'];
    if (version == null) {
      throw const FormatException(
        'Правила устаревшего формата — задайте их заново',
      );
    }
    if (version != schemaVersion) {
      throw FormatException('Неподдерживаемая версия правил: $version');
    }
    final rawMatch = (map['match'] ?? 'all').toString();
    if (rawMatch != 'all' && rawMatch != 'any') {
      throw FormatException('Неизвестный режим сопоставления: $rawMatch');
    }
    final rawRules = map['rules'];
    if (rawRules is! List) {
      throw const FormatException('Поле rules должно быть списком');
    }
    if (rawRules.length > maxRules) {
      throw const FormatException('Слишком много правил (максимум $maxRules)');
    }
    final parsed = <SmartRule>[];
    for (var i = 0; i < rawRules.length; i++) {
      final item = rawRules[i];
      if (item is! Map) {
        throw FormatException('Правило ${i + 1}: ожидался объект');
      }
      final rule = SmartRule.fromJson(item.cast<String, dynamic>());
      final error = validateSmartRule(rule, index: i);
      if (error != null) throw FormatException(error);
      parsed.add(rule);
    }
    return SmartRuleset(match: SmartMatch.fromWire(rawMatch), rules: parsed);
  }
}

/// Data snapshot needed to evaluate smart rules without touching the bridge.
class SmartEvaluationContext {
  const SmartEvaluationContext({
    required this.tracks,
    this.features = const {},
    this.favoriteIds = const {},
    this.playedRecentlyIds = const {},
  });

  final List<rust.CanonicalTrack> tracks;
  final Map<String, rust.TrackFeatures> features;
  final Set<String> favoriteIds;
  final Set<String> playedRecentlyIds;

  List<rust.CanonicalTrack> evaluate(SmartRuleset ruleset) =>
      evaluateSmartRules(ruleset, this);
}

String _textValue(
  SmartRuleField field,
  rust.CanonicalTrack track,
  rust.TrackFeatures? feature,
) => switch (field) {
  SmartRuleField.title => track.title,
  SmartRuleField.artist => track.artists.join(', '),
  SmartRuleField.album => track.album ?? '',
  SmartRuleField.camelot => feature?.camelot ?? '',
  _ => '',
};

double? _numberValue(
  SmartRuleField field,
  rust.CanonicalTrack track,
  rust.TrackFeatures? feature,
) => switch (field) {
  SmartRuleField.year => track.year?.toDouble(),
  SmartRuleField.bpm => feature?.bpm,
  SmartRuleField.energy => feature?.energy,
  SmartRuleField.durationMs => track.durationMs.toDouble(),
  _ => null,
};

bool _boolValue(
  SmartRuleField field,
  rust.CanonicalTrack track,
  SmartEvaluationContext context,
) => switch (field) {
  SmartRuleField.explicit => track.isExplicit,
  SmartRuleField.favorite => context.favoriteIds.contains(track.id),
  SmartRuleField.playedRecently => context.playedRecentlyIds.contains(track.id),
  _ => false,
};

/// Evaluates a single rule against one track.
bool matchesSmartRule(
  SmartRule rule,
  rust.CanonicalTrack track,
  SmartEvaluationContext context,
) {
  final feature = context.features[track.id];
  switch (rule.field.kind) {
    case SmartFieldKind.text:
      final haystack = _textValue(rule.field, track, feature).toLowerCase();
      final needle = rule.value.trim().toLowerCase();
      return switch (rule.operator) {
        SmartOperator.contains => haystack.contains(needle),
        SmartOperator.notContains => !haystack.contains(needle),
        SmartOperator.equals => haystack == needle,
        _ => false,
      };
    case SmartFieldKind.boolean:
      final raw = rule.value.trim();
      if (raw != 'true' && raw != 'false') return false;
      return _boolValue(rule.field, track, context) == (raw == 'true');
    case SmartFieldKind.number:
      final actual = _numberValue(rule.field, track, feature);
      if (actual == null) return false;
      final first = double.tryParse(rule.value.trim());
      if (first == null) return false;
      return switch (rule.operator) {
        SmartOperator.equals => actual == first,
        SmartOperator.greaterThan => actual > first,
        SmartOperator.lessThan => actual < first,
        SmartOperator.between => _between(actual, first, rule.value2),
        _ => false,
      };
  }
}

bool _between(double actual, double lower, String upperRaw) {
  final upper = double.tryParse(upperRaw.trim());
  if (upper == null) return false;
  return actual >= lower && actual <= upper;
}

/// Legacy Wave smart playlist rules (`wave_engine::SmartPlaylistRules` JSON).
///
/// Fields mirror the Rust struct: `{"artist":..,"only_lossless":bool,"added_within_days":u32,
/// "not_played_within_days":u32,"min_bpm":f32,"max_bpm":f32,"camelot_prefix":str,
/// "isrc_present":bool,"limit":usize}`.
class LegacySmartRules {
  const LegacySmartRules({
    this.artist,
    this.onlyLossless = false,
    this.addedWithinDays,
    this.notPlayedWithinDays,
    this.minBpm,
    this.maxBpm,
    this.camelotPrefix,
    this.isrcPresent,
    this.limit,
  });

  final String? artist;
  final bool onlyLossless;
  final int? addedWithinDays;
  final int? notPlayedWithinDays;
  final double? minBpm;
  final double? maxBpm;
  final String? camelotPrefix;
  final bool? isrcPresent;
  final int? limit;

  /// Parses legacy JSON with the Rust `serde_json` fallback semantics: malformed payloads or
  /// non-object values yield the default rules (no filters).
  static LegacySmartRules parse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const LegacySmartRules();
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const LegacySmartRules();
    }
    if (decoded is! Map) return const LegacySmartRules();
    final map = decoded.cast<String, dynamic>();
    return LegacySmartRules(
      artist: map['artist'] is String ? map['artist'] as String : null,
      onlyLossless: map['only_lossless'] == true,
      addedWithinDays: _legacyInt(map['added_within_days']),
      notPlayedWithinDays: _legacyInt(map['not_played_within_days']),
      minBpm: _legacyNumber(map['min_bpm']),
      maxBpm: _legacyNumber(map['max_bpm']),
      camelotPrefix: map['camelot_prefix'] is String
          ? map['camelot_prefix'] as String
          : null,
      isrcPresent: map['isrc_present'] is bool
          ? map['isrc_present'] as bool
          : null,
      limit: _legacyInt(map['limit']),
    );
  }

  static int? _legacyInt(Object? raw) {
    if (raw is int) return raw >= 0 ? raw : null;
    if (raw is double && raw.isFinite && raw >= 0) return raw.toInt();
    return null;
  }

  static double? _legacyNumber(Object? raw) {
    if (raw is num && raw.isFinite) return raw.toDouble();
    return null;
  }

  static String _formatNumber(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : '$value';

  /// Legacy-only criteria that have no direct v1 rule equivalent (a human-readable list for the
  /// editor hint shown before saving overwrites the JSON).
  List<String> get unsupportedInV1 => [
    if (onlyLossless) 'только lossless (only_lossless)',
    if (addedWithinDays != null)
      'добавлены за ${addedWithinDays!} дн. (added_within_days)',
    if (notPlayedWithinDays != null)
      'не прослушаны ${notPlayedWithinDays!} дн. (not_played_within_days)',
    if (isrcPresent == true) 'наличие ISRC (isrc_present)',
    if (limit != null) 'лимит ${limit!} треков (limit)',
  ];

  /// Best-effort conversion to editable v1 rules: artist → contains, BPM range → between (or
  /// greater/less than when one-sided), camelot prefix → contains. Legacy-only fields are
  /// reported through [unsupportedInV1]; [evaluateLegacyRules] keeps their exact Rust semantics.
  SmartRuleset toRuleset() {
    final rules = <SmartRule>[];
    final artistValue = artist?.trim() ?? '';
    if (artistValue.isNotEmpty) {
      rules.add(
        SmartRule(
          field: SmartRuleField.artist,
          operator: SmartOperator.contains,
          value: artistValue,
        ),
      );
    }
    final min = minBpm;
    final max = maxBpm;
    if (min != null && max != null && min <= max) {
      rules.add(
        SmartRule(
          field: SmartRuleField.bpm,
          operator: SmartOperator.between,
          value: _formatNumber(min),
          value2: _formatNumber(max),
        ),
      );
    } else {
      if (min != null) {
        rules.add(
          SmartRule(
            field: SmartRuleField.bpm,
            operator: SmartOperator.greaterThan,
            value: _formatNumber(min),
          ),
        );
      }
      if (max != null) {
        rules.add(
          SmartRule(
            field: SmartRuleField.bpm,
            operator: SmartOperator.lessThan,
            value: _formatNumber(max),
          ),
        );
      }
    }
    final prefix = camelotPrefix?.trim() ?? '';
    if (prefix.isNotEmpty) {
      rules.add(
        SmartRule(
          field: SmartRuleField.camelot,
          operator: SmartOperator.contains,
          value: prefix,
        ),
      );
    }
    return SmartRuleset(rules: rules);
  }
}

bool _isLosslessCodec(rust.AudioCodec? codec) => switch (codec) {
  rust.AudioCodec.flac || rust.AudioCodec.alac || rust.AudioCodec.wav => true,
  _ => false,
};

/// Evaluates legacy Wave rules over [tracks] mirrors `wave_engine::filter_smart_playlist`:
/// case-insensitive artist substring, lossless codec/`.flac`, added/not-played windows, ISRC
/// presence, BPM/Camelot features and the final limit. [favoriteIds] has no legacy equivalent and
/// is accepted for API symmetry.
List<rust.CanonicalTrack> evaluateLegacyRules(
  LegacySmartRules rules, {
  required List<rust.CanonicalTrack> tracks,
  required Map<String, rust.TrackFeatures> features,
  Set<String> favoriteIds = const {},
  Map<String, int> lastPlayedAtMs = const {},
  int? nowMs,
}) {
  final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final out = <rust.CanonicalTrack>[];
  final artistNeedle = rules.artist?.toLowerCase();
  final addedCutoff = rules.addedWithinDays == null
      ? null
      : now - rules.addedWithinDays! * 86400000;
  final notPlayedCutoff = rules.notPlayedWithinDays == null
      ? null
      : now - rules.notPlayedWithinDays! * 86400000;
  for (final track in tracks) {
    if (artistNeedle != null &&
        !track.artists.any((a) => a.toLowerCase().contains(artistNeedle))) {
      continue;
    }
    if (rules.onlyLossless) {
      final lossless =
          _isLosslessCodec(track.codec) ||
          (track.localPath?.toLowerCase().endsWith('.flac') ?? false);
      if (!lossless) continue;
    }
    if (addedCutoff != null && track.addedAtMs < addedCutoff) continue;
    if (notPlayedCutoff != null) {
      final lastPlayed = lastPlayedAtMs[track.id];
      if (lastPlayed != null && lastPlayed > notPlayedCutoff) continue;
    }
    if (rules.isrcPresent == true && track.isrc == null) continue;
    final feature = features[track.id];
    if (feature != null) {
      if (rules.minBpm != null) {
        final bpm = feature.bpm;
        if (bpm == null || bpm < rules.minBpm!) continue;
      }
      if (rules.maxBpm != null) {
        final bpm = feature.bpm;
        if (bpm == null || bpm > rules.maxBpm!) continue;
      }
      if (rules.camelotPrefix != null) {
        final camelot = feature.camelot;
        if (camelot == null || !camelot.startsWith(rules.camelotPrefix!)) {
          continue;
        }
      }
    } else if (rules.minBpm != null ||
        rules.maxBpm != null ||
        rules.camelotPrefix != null) {
      continue;
    }
    out.add(track);
  }
  if (rules.limit != null && out.length > rules.limit!) {
    return out.sublist(0, rules.limit!);
  }
  return out;
}

/// Parses legacy Wave JSON and evaluates it with `wave_engine::filter_smart_playlist` semantics.
List<rust.CanonicalTrack> evaluateLegacySmartRules(
  String? legacyJson, {
  required List<rust.CanonicalTrack> tracks,
  required Map<String, rust.TrackFeatures> features,
  Set<String> favoriteIds = const {},
  List<rust.PlaybackHistoryEvent> history = const [],
  int? nowMs,
}) {
  final lastPlayed = <String, int>{};
  for (final event in history) {
    if (event.trackId.isEmpty) continue;
    final started = event.startedAtMs;
    final previous = lastPlayed[event.trackId];
    if (previous == null || started > previous) {
      lastPlayed[event.trackId] = started;
    }
  }
  return evaluateLegacyRules(
    LegacySmartRules.parse(legacyJson),
    tracks: tracks,
    features: features,
    favoriteIds: favoriteIds,
    lastPlayedAtMs: lastPlayed,
    nowMs: nowMs,
  );
}

String _substituteArgs(String template, List<Object?> args) {
  var out = template;
  for (var i = 0; i < args.length; i++) {
    out = out.replaceAll('{$i}', '${args[i]}');
  }
  return out;
}

/// Compact summary of a v1 ruleset for cards and hints.
///
/// Field/operator labels and the summary sentence stay Russian source strings by default;
/// pass [tr]/[trArgs] (for example `context.tr`/`context.trArgs`) to localize them.
String describeSmartRuleset(
  SmartRuleset ruleset, {
  String Function(String source)? tr,
  String Function(String template, List<Object?> args)? trArgs,
}) {
  String t(String source) => tr == null ? source : tr(source);
  String ta(String template, List<Object?> args) =>
      trArgs == null ? _substituteArgs(template, args) : trArgs(template, args);
  if (ruleset.rules.isEmpty) {
    return t('Правила не заданы — треков не будет');
  }
  final joiner = ruleset.match == SmartMatch.all
      ? ' ${t('И')} '
      : ' ${t('ИЛИ')} ';
  final parts = <String>[];
  for (final rule in ruleset.rules.take(3)) {
    final value = rule.usesSecondValue
        ? '${rule.value}–${rule.value2}'
        : rule.value;
    parts.add('${t(rule.field.label)} ${t(rule.operator.label)} $value');
  }
  final suffix = ruleset.rules.length > 3
      ? ' … +${ruleset.rules.length - 3}'
      : '';
  return ta('Правила: {0}', ['${parts.join(joiner)}$suffix']);
}

/// Returns library tracks matching [ruleset]. An empty or invalid ruleset matches nothing.
List<rust.CanonicalTrack> evaluateSmartRules(
  SmartRuleset ruleset,
  SmartEvaluationContext context,
) {
  if (ruleset.rules.isEmpty) return const [];
  if (ruleset.validate().isNotEmpty) return const [];
  if (ruleset.match == SmartMatch.all) {
    return [
      for (final track in context.tracks)
        if (ruleset.rules.every(
          (rule) => matchesSmartRule(rule, track, context),
        ))
          track,
    ];
  }
  return [
    for (final track in context.tracks)
      if (ruleset.rules.any((rule) => matchesSmartRule(rule, track, context)))
        track,
  ];
}
