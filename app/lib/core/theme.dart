import 'package:material_ui/material_ui.dart';

/// AMOLED-first dark theme with Material 3 tokens.
class OmniTheme {
  OmniTheme._();

  static const Color amoledBlack = Color(0xFF000000);
  static const Color panel = Color(0xFF0B0F17);
  static const Color accent = Color(0xFF7C5CFF);
  static const Color accentAlt = Color(0xFF28D7C0);

  static ThemeData dark() {
    final scheme =
        ColorScheme.fromSeed(
          seedColor: accent,
          brightness: Brightness.dark,
        ).copyWith(
          surface: panel,
          surfaceContainerLowest: amoledBlack,
          surfaceContainerLow: const Color(0xFF0F1522),
          surfaceContainer: const Color(0xFF121A2A),
          surfaceContainerHigh: const Color(0xFF172033),
          primary: accent,
          secondary: accentAlt,
        );
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: amoledBlack,
      canvasColor: amoledBlack,
      appBarTheme: const AppBarTheme(
        backgroundColor: amoledBlack,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.2,
          color: Colors.white,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: panel,
        indicatorColor: accent.withValues(alpha: 0.22),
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
        backgroundColor: panel,
        indicatorColor: accent.withValues(alpha: 0.22),
      ),
      cardTheme: CardThemeData(
        color: panel,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: panel,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: panel,
        selectedColor: accent.withValues(alpha: 0.28),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: accent,
        thumbColor: Colors.white,
        inactiveTrackColor: Colors.white.withValues(alpha: 0.14),
        overlayColor: accent.withValues(alpha: 0.18),
      ),
      snackBarTheme: const SnackBarThemeData(
        backgroundColor: Color(0xFF1B2438),
      ),
    );
  }
}
