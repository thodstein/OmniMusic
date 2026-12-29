import 'package:material_ui/material_ui.dart';

/// AMOLED-first Material 3 theme with selectable accent presets and optional light variant.
class OmniTheme {
  OmniTheme._();

  static const Color amoledBlack = Color(0xFF000000);
  static const Color panel = Color(0xFF0B0F17);
  static const Color accent = Color(0xFF7C5CFF);
  static const Color accentAlt = Color(0xFF28D7C0);

  static const Map<String, (Color, Color)> _presets = {
    'violet': (Color(0xFF7C5CFF), Color(0xFF28D7C0)),
    'cyan': (Color(0xFF22C7E8), Color(0xFF6EE7B7)),
    'amber': (Color(0xFFFFB020), Color(0xFF7DD3FC)),
    'rose': (Color(0xFFFF5C8A), Color(0xFFFFC857)),
    'emerald': (Color(0xFF10B981), Color(0xFF60A5FA)),
  };

  static Color accentFor(String preset) => _presets[preset]?.$1 ?? accent;

  static Color accentAltFor(String preset) => _presets[preset]?.$2 ?? accentAlt;

  /// Dark theme; [amoled] uses pure `#000000` background (default) or Material dark surfaces.
  static ThemeData dark({String accentPreset = 'violet', bool amoled = true}) {
    final primary = accentFor(accentPreset);
    final secondary = accentAltFor(accentPreset);
    final scheme =
        ColorScheme.fromSeed(
          seedColor: primary,
          brightness: Brightness.dark,
        ).copyWith(
          surface: panel,
          surfaceContainerLowest: amoled
              ? amoledBlack
              : const Color(0xFF0B0F17),
          surfaceContainerLow: const Color(0xFF0F1522),
          surfaceContainer: const Color(0xFF121A2A),
          surfaceContainerHigh: const Color(0xFF172033),
          primary: primary,
          secondary: secondary,
        );
    final background = amoled ? amoledBlack : const Color(0xFF0B0F17);
    return _baseTheme(
      scheme: scheme,
      background: background,
      primary: primary,
      isDark: true,
    );
  }

  /// Light Material 3 theme using the same accent preset.
  static ThemeData light({String accentPreset = 'violet'}) {
    final primary = accentFor(accentPreset);
    final secondary = accentAltFor(accentPreset);
    final scheme = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: Brightness.light,
    ).copyWith(primary: primary, secondary: secondary);
    return _baseTheme(
      scheme: scheme,
      background: scheme.surface,
      primary: primary,
      isDark: false,
    );
  }

  static ThemeData _baseTheme({
    required ColorScheme scheme,
    required Color background,
    required Color primary,
    required bool isDark,
  }) {
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.black.withValues(alpha: 0.08);
    return ThemeData(
      useMaterial3: true,
      brightness: scheme.brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      canvasColor: background,
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.2,
          color: scheme.onSurface,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: isDark ? panel : scheme.surfaceContainer,
        indicatorColor: primary.withValues(alpha: 0.22),
        surfaceTintColor: Colors.transparent,
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontSize: 12,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w500,
          ),
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: isDark ? panel : scheme.surfaceContainer,
        indicatorColor: primary.withValues(alpha: 0.22),
      ),
      cardTheme: CardThemeData(
        color: isDark ? panel : scheme.surfaceContainerLow,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: borderColor),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? panel : scheme.surfaceContainerLow,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: borderColor),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: borderColor),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: isDark ? panel : scheme.surfaceContainerLow,
        selectedColor: primary.withValues(alpha: 0.28),
        side: BorderSide(color: borderColor),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: primary,
        thumbColor: scheme.onPrimary,
        inactiveTrackColor: scheme.onSurface.withValues(alpha: 0.14),
        overlayColor: primary.withValues(alpha: 0.18),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: isDark
            ? const Color(0xFF1B2438)
            : scheme.inverseSurface,
      ),
    );
  }
}
