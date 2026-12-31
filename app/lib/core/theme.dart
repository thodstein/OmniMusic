import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import 'omni_tokens.dart';
import 'theme_preset.dart';

/// AMOLED-first Material 3 Expressive theme with selectable accent presets and optional light variant.
class OmniTheme {
  OmniTheme._();

  static const Color amoledBlack = Color(0xFF000000);
  static const Color panel = Color(0xFF0B1018);
  static const Color accent = Color(0xFF7C5CFF);
  static const Color accentAlt = Color(0xFF28D7C0);

  /// Deep neutral backdrop used instead of pure black when AMOLED is disabled.
  static const Color deepBackground = Color(0xFF05070C);

  static const Color _surfaceContainerLow = Color(0xFF0D121C);
  static const Color _surfaceContainer = Color(0xFF101724);
  static const Color _surfaceContainerHigh = Color(0xFF141C2C);
  static const Color _surfaceContainerHighest = Color(0xFF1A2436);
  static const Color _onSurfaceDark = Color(0xFFE8EDF6);
  static const Color _onSurfaceVariantDark = Color(0xFF9BA6BD);

  static const Map<String, (Color, Color)> _presets = {
    'violet': (Color(0xFF7C5CFF), Color(0xFF28D7C0)),
    'cyan': (Color(0xFF22C7E8), Color(0xFF6EE7B7)),
    'amber': (Color(0xFFFFB020), Color(0xFF7DD3FC)),
    'rose': (Color(0xFFFF5C8A), Color(0xFFFFC857)),
    'emerald': (Color(0xFF10B981), Color(0xFF60A5FA)),
  };

  static Color accentFor(String preset) => _presets[preset]?.$1 ?? accent;

  static Color accentAltFor(String preset) => _presets[preset]?.$2 ?? accentAlt;

  /// Picks a foreground ink that keeps readable contrast on a filled accent surface.
  static Color _onAccent(Color color) =>
      color.computeLuminance() > 0.179 ? const Color(0xFF0A0C10) : Colors.white;

  /// Dark theme; [amoled] uses pure `#000000` background (default) or deep `#05070C`.
  /// [seedOverride] (artwork palette) replaces the preset seed color when provided.
  /// [preset] (an imported custom theme) overrides the accent preset, palette seed and
  /// surfaces when it is a dark preset.
  static ThemeData dark({
    String accentPreset = 'violet',
    bool amoled = true,
    Color? seedOverride,
    bool compactDensity = false,
    bool animationsEnabled = true,
    ThemePreset? preset,
  }) {
    if (preset != null && preset.isDark) {
      return _baseTheme(
        scheme: _presetDarkScheme(preset),
        background: preset.effectiveBackground,
        compactDensity: compactDensity,
        animationsEnabled: animationsEnabled,
      );
    }
    final primary = seedOverride ?? accentFor(accentPreset);
    final seeded = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: Brightness.dark,
    );
    final secondary = seedOverride != null
        ? seeded.tertiary
        : accentAltFor(accentPreset);
    final background = amoled ? amoledBlack : deepBackground;
    final scheme = seeded.copyWith(
      primary: primary,
      onPrimary: _onAccent(primary),
      primaryContainer: Color.alphaBlend(
        primary.withValues(alpha: 0.24),
        panel,
      ),
      onPrimaryContainer: _onSurfaceDark,
      secondary: secondary,
      onSecondary: _onAccent(secondary),
      secondaryContainer: Color.alphaBlend(
        secondary.withValues(alpha: 0.22),
        panel,
      ),
      onSecondaryContainer: _onSurfaceDark,
      surface: panel,
      onSurface: _onSurfaceDark,
      onSurfaceVariant: _onSurfaceVariantDark,
      surfaceContainerLowest: background,
      surfaceContainerLow: _surfaceContainerLow,
      surfaceContainer: _surfaceContainer,
      surfaceContainerHigh: _surfaceContainerHigh,
      surfaceContainerHighest: _surfaceContainerHighest,
      surfaceTint: Colors.transparent,
      outline: Colors.white.withValues(alpha: 0.16),
      outlineVariant: Colors.white.withValues(alpha: 0.08),
    );
    return _baseTheme(
      scheme: scheme,
      background: background,
      compactDensity: compactDensity,
      animationsEnabled: animationsEnabled,
    );
  }

  /// Light Material 3 theme using the same accent preset.
  /// [preset] (an imported custom theme) overrides the accents and surfaces when it is
  /// a light preset.
  static ThemeData light({
    String accentPreset = 'violet',
    Color? seedOverride,
    bool compactDensity = false,
    bool animationsEnabled = true,
    ThemePreset? preset,
  }) {
    if (preset != null && preset.isLight) {
      return _baseTheme(
        scheme: _presetLightScheme(preset),
        background: preset.background,
        compactDensity: compactDensity,
        animationsEnabled: animationsEnabled,
      );
    }
    final primary = seedOverride ?? accentFor(accentPreset);
    final seeded = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: Brightness.light,
    );
    final secondary = seedOverride != null
        ? seeded.tertiary
        : accentAltFor(accentPreset);
    final scheme = seeded.copyWith(
      primary: primary,
      onPrimary: _onAccent(primary),
      secondary: secondary,
      onSecondary: _onAccent(secondary),
      surfaceTint: Colors.transparent,
      outlineVariant: Colors.black.withValues(alpha: 0.10),
    );
    return _baseTheme(
      scheme: scheme,
      background: scheme.surface,
      compactDensity: compactDensity,
      animationsEnabled: animationsEnabled,
    );
  }

  /// Dark scheme derived from an imported custom theme preset. Surfaces derive from
  /// the preset surface so the whole UI follows the preset palette, while text inks
  /// stay on the tested light-on-dark ramp for readability.
  static ColorScheme _presetDarkScheme(ThemePreset preset) {
    final primary = preset.primary;
    final secondary = preset.secondary;
    final surface = preset.surface;
    final seeded = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: Brightness.dark,
    );
    return seeded.copyWith(
      primary: primary,
      onPrimary: _onAccent(primary),
      primaryContainer: Color.alphaBlend(
        primary.withValues(alpha: 0.24),
        surface,
      ),
      onPrimaryContainer: _onSurfaceDark,
      secondary: secondary,
      onSecondary: _onAccent(secondary),
      secondaryContainer: Color.alphaBlend(
        secondary.withValues(alpha: 0.22),
        surface,
      ),
      onSecondaryContainer: _onSurfaceDark,
      surface: surface,
      onSurface: _onSurfaceDark,
      onSurfaceVariant: _onSurfaceVariantDark,
      surfaceContainerLowest: preset.effectiveBackground,
      surfaceContainerLow: Color.alphaBlend(
        Colors.white.withValues(alpha: 0.02),
        surface,
      ),
      surfaceContainer: Color.alphaBlend(
        Colors.white.withValues(alpha: 0.04),
        surface,
      ),
      surfaceContainerHigh: Color.alphaBlend(
        Colors.white.withValues(alpha: 0.07),
        surface,
      ),
      surfaceContainerHighest: Color.alphaBlend(
        Colors.white.withValues(alpha: 0.10),
        surface,
      ),
      surfaceTint: Colors.transparent,
      outline: Colors.white.withValues(alpha: 0.16),
      outlineVariant: Colors.white.withValues(alpha: 0.08),
    );
  }

  /// Light scheme derived from an imported custom theme preset.
  static ColorScheme _presetLightScheme(ThemePreset preset) {
    final primary = preset.primary;
    final secondary = preset.secondary;
    final seeded = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: Brightness.light,
    );
    return seeded.copyWith(
      primary: primary,
      onPrimary: _onAccent(primary),
      secondary: secondary,
      onSecondary: _onAccent(secondary),
      surface: preset.surface,
      surfaceContainerLowest: preset.background,
      surfaceTint: Colors.transparent,
      outlineVariant: Colors.black.withValues(alpha: 0.10),
    );
  }

  static TextTheme _textTheme(ColorScheme scheme) {
    final typography = Typography.material2025(
      platform: defaultTargetPlatform,
      colorScheme: scheme,
    );
    // Use the dark-surface baseline text colours for dark themes, light baseline for light
    // themes; picking `.black` for both made every unstyled Text unreadable in dark mode.
    final base =
        (scheme.brightness == Brightness.dark
                ? typography.white
                : typography.black)
            .apply(
              fontFamily: 'Poppins',
              bodyColor: scheme.onSurface,
              displayColor: scheme.onSurface,
            );
    return base.copyWith(
      displaySmall: base.displaySmall?.copyWith(
        fontSize: 30,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.5,
        height: 1.15,
      ),
      headlineMedium: base.headlineMedium?.copyWith(
        fontSize: 27,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.4,
        height: 1.18,
      ),
      headlineSmall: base.headlineSmall?.copyWith(
        fontSize: 24,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.3,
        height: 1.2,
      ),
      titleLarge: base.titleLarge?.copyWith(
        fontSize: 20,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.2,
        height: 1.25,
      ),
      titleMedium: base.titleMedium?.copyWith(
        fontSize: 15.5,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.1,
        height: 1.3,
      ),
      titleSmall: base.titleSmall?.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w700,
        height: 1.3,
      ),
      bodyLarge: base.bodyLarge?.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        height: 1.4,
      ),
      bodyMedium: base.bodyMedium?.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w500,
        height: 1.4,
      ),
      bodySmall: base.bodySmall?.copyWith(
        fontSize: 12.5,
        fontWeight: FontWeight.w500,
        height: 1.35,
      ),
      labelLarge: base.labelLarge?.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.1,
      ),
      labelMedium: base.labelMedium?.copyWith(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
      ),
      labelSmall: base.labelSmall?.copyWith(
        fontSize: 11.5,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.2,
        height: 1.3,
      ),
    );
  }

  static ThemeData _baseTheme({
    required ColorScheme scheme,
    required Color background,
    required bool compactDensity,
    required bool animationsEnabled,
  }) {
    final isDark = scheme.brightness == Brightness.dark;
    final primary = scheme.primary;
    final hairline = scheme.outlineVariant;
    final visualDensity = compactDensity
        ? VisualDensity.compact
        : VisualDensity.standard;
    final inputFill = scheme.surfaceContainerLow;
    final sheetColor = isDark ? scheme.surface : scheme.surfaceContainerLow;
    final surfaceHigh = scheme.surfaceContainerHigh;
    final surfaceHighest = scheme.surfaceContainerHighest;
    final textTheme = _textTheme(scheme);
    final bodyTextStyle = TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.1,
    );
    final subtleTextStyle = TextStyle(
      fontSize: 13.5,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.1,
    );
    final mutedIcon = scheme.onSurface.withValues(alpha: 0.74);
    final disabledInk = scheme.onSurface.withValues(alpha: 0.38);

    return ThemeData(
      useMaterial3: true,
      brightness: scheme.brightness,
      fontFamily: 'Poppins',
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      canvasColor: background,
      textTheme: textTheme,
      visualDensity: visualDensity,
      // InkRipple is compatible with every Flutter test/desktop shader backend
      // (material_ui's ink_sparkle shader only ships Vulkan stages and breaks SkSL).
      splashFactory: animationsEnabled
          ? InkRipple.splashFactory
          : NoSplash.splashFactory,
      splashColor: primary.withValues(alpha: 0.10),
      highlightColor: primary.withValues(alpha: 0.05),
      hoverColor: scheme.onSurface.withValues(alpha: 0.05),
      appBarTheme: AppBarThemeData(
        backgroundColor: background,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.2,
          color: scheme.onSurface,
        ),
        iconTheme: IconThemeData(color: scheme.onSurface, size: 22),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 44),
          padding: const EdgeInsets.symmetric(horizontal: OmniSpace.xl),
          shape: const StadiumBorder(),
          textStyle: bodyTextStyle,
          backgroundColor: primary,
          foregroundColor: scheme.onPrimary,
          disabledBackgroundColor: scheme.onSurface.withValues(alpha: 0.12),
          disabledForegroundColor: disabledInk,
          elevation: 0,
          splashFactory: animationsEnabled
              ? InkRipple.splashFactory
              : NoSplash.splashFactory,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 44),
          padding: const EdgeInsets.symmetric(horizontal: OmniSpace.xl),
          shape: const StadiumBorder(),
          textStyle: bodyTextStyle,
          foregroundColor: scheme.onSurface,
          disabledForegroundColor: disabledInk,
          side: BorderSide(color: hairline, width: 1),
          backgroundColor: isDark ? Colors.white.withValues(alpha: 0.03) : null,
          surfaceTintColor: Colors.transparent,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(40, 36),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          shape: const StadiumBorder(),
          textStyle: subtleTextStyle,
          foregroundColor: primary,
          disabledForegroundColor: disabledInk,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.padded,
          shape: const WidgetStatePropertyAll(CircleBorder()),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.disabled) ? disabledInk : mutedIcon,
          ),
          overlayColor: WidgetStateProperty.resolveWith(
            (states) => primary.withValues(
              alpha: states.contains(WidgetState.pressed) ? 0.16 : 0.08,
            ),
          ),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.hovered) ||
                    states.contains(WidgetState.focused)
                ? scheme.onSurface.withValues(alpha: 0.05)
                : Colors.transparent,
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: isDark
            ? Colors.white.withValues(alpha: 0.05)
            : scheme.surfaceContainerLow,
        selectedColor: primary.withValues(alpha: 0.22),
        disabledColor: scheme.onSurface.withValues(alpha: 0.06),
        color: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return scheme.onSurface.withValues(alpha: 0.06);
          }
          if (states.contains(WidgetState.selected)) {
            return primary.withValues(alpha: 0.22);
          }
          return isDark
              ? Colors.white.withValues(alpha: 0.05)
              : scheme.surfaceContainerLow;
        }),
        side: BorderSide(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : scheme.outlineVariant,
          width: 1,
        ),
        shape: const StadiumBorder(),
        showCheckmark: false,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        labelPadding: const EdgeInsets.symmetric(horizontal: OmniSpace.xxs),
        labelStyle: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: WidgetStateColor.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? primary
                : scheme.onSurfaceVariant,
          ),
        ),
        secondaryLabelStyle: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: primary,
        ),
        iconTheme: IconThemeData(
          size: 16,
          color: WidgetStateColor.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? primary
                : scheme.onSurfaceVariant,
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: inputFill,
        isDense: false,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: OmniSpace.lg,
          vertical: 14,
        ),
        hintStyle: TextStyle(
          color: scheme.onSurfaceVariant,
          fontSize: 14,
          fontWeight: FontWeight.w400,
        ),
        labelStyle: TextStyle(color: scheme.onSurfaceVariant, fontSize: 14),
        floatingLabelStyle: TextStyle(color: primary, fontSize: 13.5),
        prefixIconColor: scheme.onSurfaceVariant,
        suffixIconColor: scheme.onSurfaceVariant,
        hoverColor: scheme.onSurface.withValues(alpha: 0.02),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniRadii.lg),
          borderSide: BorderSide(color: hairline, width: 1),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniRadii.lg),
          borderSide: BorderSide(color: hairline, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniRadii.lg),
          borderSide: BorderSide(color: primary, width: 1.5),
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniRadii.lg),
          borderSide: BorderSide(
            color: scheme.onSurface.withValues(alpha: 0.04),
            width: 1,
          ),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniRadii.lg),
          borderSide: BorderSide(color: scheme.error, width: 1),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(OmniRadii.lg),
          borderSide: BorderSide(color: scheme.error, width: 1.5),
        ),
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 4,
        activeTrackColor: primary,
        inactiveTrackColor: scheme.onSurface.withValues(alpha: 0.12),
        secondaryActiveTrackColor: scheme.secondary,
        disabledActiveTrackColor: scheme.onSurface.withValues(alpha: 0.18),
        disabledInactiveTrackColor: scheme.onSurface.withValues(alpha: 0.08),
        thumbColor: scheme.onPrimary,
        disabledThumbColor: scheme.onSurface.withValues(alpha: 0.38),
        overlayColor: primary.withValues(alpha: 0.16),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.5),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 17),
        trackShape: const RoundedRectSliderTrackShape(),
        trackGap: 3,
        valueIndicatorColor: primary,
        valueIndicatorTextStyle: TextStyle(
          color: scheme.onPrimary,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
        showValueIndicator: ShowValueIndicator.never,
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          shape: const WidgetStatePropertyAll(StadiumBorder()),
          visualDensity: visualDensity,
          minimumSize: const WidgetStatePropertyAll(Size(48, 38)),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 14),
          ),
          textStyle: const WidgetStatePropertyAll(
            TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.1,
            ),
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? primary
                : scheme.onSurfaceVariant,
          ),
          iconColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? primary
                : scheme.onSurfaceVariant,
          ),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? primary.withValues(alpha: 0.22)
                : Colors.transparent,
          ),
          side: WidgetStatePropertyAll(BorderSide(color: hairline, width: 1)),
          overlayColor: WidgetStatePropertyAll(primary.withValues(alpha: 0.08)),
        ),
      ),
      cardTheme: CardThemeData(
        color: isDark ? scheme.surface : scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniRadii.xl),
          side: BorderSide(color: hairline),
        ),
      ),
      listTileTheme: ListTileThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniRadii.lg),
        ),
        iconColor: scheme.onSurfaceVariant,
        textColor: scheme.onSurface,
        selectedColor: primary,
        tileColor: Colors.transparent,
        selectedTileColor: primary.withValues(alpha: 0.12),
        contentPadding: const EdgeInsets.symmetric(horizontal: OmniSpace.md),
        horizontalTitleGap: OmniSpace.md,
        minLeadingWidth: 24,
        minVerticalPadding: 6,
        titleTextStyle: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.1,
          color: scheme.onSurface,
        ),
        subtitleTextStyle: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
          color: scheme.onSurfaceVariant,
        ),
        leadingAndTrailingTextStyle: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: scheme.onSurfaceVariant,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainer,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniRadii.xxl),
          side: BorderSide(color: hairline),
        ),
        titleTextStyle: textTheme.titleLarge?.copyWith(
          fontSize: 19,
          fontWeight: FontWeight.w800,
        ),
        contentTextStyle: textTheme.bodyMedium?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
        actionsPadding: const EdgeInsets.fromLTRB(
          OmniSpace.lg,
          0,
          OmniSpace.lg,
          14,
        ),
        insetPadding: const EdgeInsets.symmetric(
          horizontal: OmniSpace.xxl,
          vertical: OmniSpace.xxl,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: surfaceHighest,
        actionTextColor: primary,
        contentTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 13,
          fontWeight: FontWeight.w500,
          height: 1.35,
        ),
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: hairline),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: sheetColor,
        modalBackgroundColor: sheetColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        modalElevation: 0,
        showDragHandle: true,
        dragHandleColor: scheme.onSurfaceVariant.withValues(alpha: 0.4),
        dragHandleSize: const Size(36, 4),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: OmniRadii.sheet,
          side: BorderSide(color: hairline),
        ),
      ),
      expansionTileTheme: ExpansionTileThemeData(
        backgroundColor: Colors.transparent,
        collapsedBackgroundColor: Colors.transparent,
        shape: const Border(),
        collapsedShape: const Border(),
        iconColor: scheme.onSurfaceVariant,
        collapsedIconColor: scheme.onSurfaceVariant,
        textColor: scheme.onSurface,
        collapsedTextColor: scheme.onSurface,
      ),
      dividerTheme: DividerThemeData(color: hairline, thickness: 1, space: 16),
      scrollbarTheme: ScrollbarThemeData(
        thickness: const WidgetStatePropertyAll(6),
        radius: const Radius.circular(3),
        thumbVisibility: const WidgetStatePropertyAll(false),
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => scheme.onSurface.withValues(
            alpha: states.contains(WidgetState.dragged) ? 0.4 : 0.22,
          ),
        ),
        trackColor: const WidgetStatePropertyAll(Colors.transparent),
        crossAxisMargin: 2,
        mainAxisMargin: 2,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: isDark
              ? scheme.surfaceContainerHighest
              : scheme.inverseSurface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: hairline),
        ),
        textStyle: TextStyle(
          color: isDark ? scheme.onSurface : scheme.onInverseSurface,
          fontSize: 12,
          fontWeight: FontWeight.w500,
          height: 1.3,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        waitDuration: const Duration(milliseconds: 400),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surfaceHigh,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: hairline),
        ),
        textStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 13.5,
          fontWeight: FontWeight.w500,
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: primary,
        linearTrackColor: scheme.onSurface.withValues(alpha: 0.08),
        circularTrackColor: Colors.transparent,
        linearMinHeight: 2,
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: OmniSizes.navBarHeight,
        backgroundColor: isDark ? scheme.surface : scheme.surfaceContainer,
        indicatorColor: primary.withValues(alpha: 0.22),
        indicatorShape: const StadiumBorder(),
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            size: 24,
            color: states.contains(WidgetState.selected)
                ? primary
                : scheme.onSurfaceVariant,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontSize: 11.5,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w500,
            letterSpacing: 0.1,
            color: states.contains(WidgetState.selected)
                ? scheme.onSurface
                : scheme.onSurfaceVariant,
          ),
        ),
        overlayColor: WidgetStateProperty.resolveWith(
          (states) => primary.withValues(
            alpha: states.contains(WidgetState.pressed) ? 0.14 : 0.06,
          ),
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: isDark ? scheme.surface : scheme.surfaceContainer,
        indicatorColor: primary.withValues(alpha: 0.22),
        indicatorShape: const StadiumBorder(),
        selectedIconTheme: IconThemeData(color: primary, size: 22),
        unselectedIconTheme: IconThemeData(
          color: scheme.onSurfaceVariant,
          size: 22,
        ),
        selectedLabelTextStyle: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
        unselectedLabelTextStyle: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
