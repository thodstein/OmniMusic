import 'dart:convert';

import 'package:material_ui/material_ui.dart'
    show Brightness, Color, ColorScheme;

/// JSON marker so pasted text that is not an OmniMusic theme is rejected early.
const String themePresetFormat = 'omnimusic-theme';

/// Current schema version of the exported theme preset payload.
const int themePresetVersion = 1;

/// Maximum length of the preset display name.
const int themePresetMaxNameLength = 48;

/// Maximum length of the optional author field.
const int themePresetMaxAuthorLength = 48;

/// Upper bound for an imported payload so clipboard garbage cannot exhaust memory.
const int _maxPresetPayloadLength = 4096;

final RegExp _hexColorPattern = RegExp(r'^#[0-9a-fA-F]{6}$');

/// Validation/import error carrying a user-readable message (Russian UI).
class ThemePresetException implements Exception {
  const ThemePresetException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Portable, user-shareable OmniMusic theme preset: palette seam for «Плагины тем».
///
/// The preset deliberately carries only explicit, validated colours (no arbitrary
/// `ThemeData` serialization), so importing a preset can never inject code or
/// unexpected platform state into the app.
class ThemePreset {
  const ThemePreset({
    required this.name,
    required this.brightness,
    required this.primary,
    required this.secondary,
    required this.surface,
    required this.background,
    this.amoled = false,
    this.author,
  });

  /// Display name shown in Settings and inside the exported JSON.
  final String name;

  /// `dark` or `light`.
  final String brightness;

  final Color primary;
  final Color secondary;
  final Color surface;
  final Color background;

  /// Pure `#000000` scaffold background for dark presets.
  final bool amoled;

  final String? author;

  bool get isDark => brightness == 'dark';

  bool get isLight => brightness == 'light';

  Brightness get materialBrightness =>
      isLight ? Brightness.light : Brightness.dark;

  /// Background actually used for the scaffold: AMOLED presets force pure black.
  Color get effectiveBackground =>
      isDark && amoled ? const Color(0xFF000000) : background;

  /// Builds a preset describing an existing [ColorScheme] (used by «Экспорт темы»).
  factory ThemePreset.fromColorScheme({
    required String name,
    required ColorScheme scheme,
    required Color background,
    bool amoled = false,
    String? author,
  }) {
    return ThemePreset(
      name: name.trim().isEmpty ? 'Тема OmniMusic' : name.trim(),
      brightness: scheme.brightness == Brightness.light ? 'light' : 'dark',
      primary: scheme.primary,
      secondary: scheme.secondary,
      surface: scheme.surface,
      background: background,
      amoled: amoled,
      author: author,
    );
  }

  /// Validates every field and throws [ThemePresetException] with a readable reason.
  void validate() {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw const ThemePresetException('Укажите название темы');
    }
    if (trimmedName.length > themePresetMaxNameLength) {
      throw const ThemePresetException(
        'Название темы длиннее $themePresetMaxNameLength символов',
      );
    }
    if (brightness != 'dark' && brightness != 'light') {
      throw const ThemePresetException(
        'Яркость темы должна быть "dark" или "light"',
      );
    }
    final trimmedAuthor = author?.trim();
    if (trimmedAuthor != null &&
        trimmedAuthor.length > themePresetMaxAuthorLength) {
      throw const ThemePresetException(
        'Автор темы длиннее $themePresetMaxAuthorLength символов',
      );
    }
  }

  Map<String, dynamic> toJson() => {
    'format': themePresetFormat,
    'version': themePresetVersion,
    'name': name.trim(),
    'brightness': brightness,
    'primary': colorToHex(primary),
    'secondary': colorToHex(secondary),
    'surface': colorToHex(surface),
    'background': colorToHex(background),
    'amoled': amoled,
    if (author != null && author!.trim().isNotEmpty) 'author': author!.trim(),
  };

  /// Parses a decoded map with strict validation of every field.
  factory ThemePreset.fromJson(Map<String, dynamic> json) {
    final format = json['format'];
    if (format != themePresetFormat) {
      throw const ThemePresetException(
        'Это не тема OmniMusic: ожидается "format": "$themePresetFormat"',
      );
    }
    final version = json['version'];
    if (version is! int || version != themePresetVersion) {
      throw const ThemePresetException(
        'Неподдерживаемая версия формата темы (нужна версия $themePresetVersion)',
      );
    }
    final name = _requireString(json, 'name');
    final brightness = _requireString(json, 'brightness');
    final amoled = json['amoled'];
    if (amoled != null && amoled is! bool) {
      throw const ThemePresetException(
        'Поле "amoled" должно быть true или false',
      );
    }
    final authorRaw = json['author'];
    if (authorRaw != null && authorRaw is! String) {
      throw const ThemePresetException('Поле "author" должно быть строкой');
    }
    final preset = ThemePreset(
      name: name,
      brightness: brightness,
      primary: _requireHexColor(json, 'primary'),
      secondary: _requireHexColor(json, 'secondary'),
      surface: _requireHexColor(json, 'surface'),
      background: _requireHexColor(json, 'background'),
      amoled: amoled as bool? ?? false,
      author: (authorRaw as String?)?.trim(),
    );
    preset.validate();
    return preset;
  }
}

/// Encodes [preset] as pretty-printed JSON suitable for the clipboard.
String encodeThemePreset(ThemePreset preset) {
  preset.validate();
  return const JsonEncoder.withIndent('  ').convert(preset.toJson());
}

/// Decodes and validates an imported theme preset JSON string.
///
/// Throws [ThemePresetException] with a readable message for any malformed input.
ThemePreset decodeThemePreset(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    throw const ThemePresetException('Вставьте JSON темы');
  }
  if (trimmed.length > _maxPresetPayloadLength) {
    throw const ThemePresetException('JSON темы слишком большой');
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } on FormatException {
    throw const ThemePresetException('Некорректный JSON темы');
  }
  if (decoded is! Map<String, dynamic>) {
    throw const ThemePresetException('Ожидается JSON-объект темы');
  }
  return ThemePreset.fromJson(decoded);
}

/// Non-throwing variant for rendering: returns `null` when the stored preset is
/// missing or corrupt instead of breaking the whole app theme.
ThemePreset? tryDecodeThemePreset(String? raw) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  try {
    return decodeThemePreset(trimmed);
  } on ThemePresetException {
    return null;
  }
}

/// Formats a colour as `#RRGGBB` (alpha is intentionally dropped from presets).
String colorToHex(Color color) {
  final rgb = color.toARGB32() & 0xFFFFFF;
  return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

/// Parses `#RRGGBB` into an opaque [Color]; throws [ThemePresetException] otherwise.
Color colorFromHex(String hex, {String field = 'цвет'}) {
  final trimmed = hex.trim();
  if (!_hexColorPattern.hasMatch(trimmed)) {
    throw ThemePresetException('Некорректный цвет "$field": ожидается #RRGGBB');
  }
  return Color(0xFF000000 | int.parse(trimmed.substring(1), radix: 16));
}

String _requireString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! String) {
    throw ThemePresetException('Поле "$key" должно быть строкой');
  }
  return value;
}

Color _requireHexColor(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! String) {
    throw ThemePresetException('Поле "$key" должно быть цветом #RRGGBB');
  }
  return colorFromHex(value, field: key);
}
