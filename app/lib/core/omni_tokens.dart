import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

/// Spacing scale (base 4) shared by all OmniMusic surfaces.
///
/// Inspired by MusicPod `A.*` dimens and YumaPlayer tokens: one scale instead of ad-hoc
/// `SizedBox(height: 14)` values.
class OmniSpace {
  const OmniSpace._();

  static const double xxs = 4;
  static const double xs = 6;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;
  static const double xxxl = 32;
  static const double huge = 48;
}

/// Corner radius scale (MusicPod/YumaPlayer: 8 / 12 / 16 / 20 / 28, sheet 32, pills full).
class OmniRadii {
  const OmniRadii._();

  static const double xs = 6;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 28;
  static const double hero = 32;
  static const double pill = 999;

  static BorderRadius get card => BorderRadius.circular(lg);
  static BorderRadius get cardLarge => BorderRadius.circular(xl);
  static BorderRadius get artwork => BorderRadius.circular(xxl);
  static BorderRadius get sheet =>
      const BorderRadius.vertical(top: Radius.circular(hero));
  static BorderRadius get pillAll => BorderRadius.circular(pill);
}

/// Layout breakpoints used by the adaptive shell.
class OmniBreakpoints {
  const OmniBreakpoints._();

  /// Bottom navigation on phones, side rail on wider windows.
  static const double compact = 600;

  /// Persistent sidebar + top bar (desktop shell).
  static const double shell = 1000;

  /// Persistent "Now playing" inspector pane next to the content.
  static const double nowPlayingPanel = 1200;

  /// Extra-wide desktop layout (larger paddings, full transport dock).
  static const double wide = 1380;
}

/// Motion durations and curves so every surface animates consistently.
class OmniMotion {
  const OmniMotion._();

  static const Duration fast = Duration(milliseconds: 120);
  static const Duration normal = Duration(milliseconds: 220);
  static const Duration slow = Duration(milliseconds: 360);
  static const Curve emphasized = Curves.easeOutCubic;
  static const Curve standard = Curves.easeInOutCubic;
}

/// Dynamic colour helpers: turn any seed (brand preset or artwork accent) into the vivid
/// aurora palette used across backgrounds, hero cards and controls (Yandex Music / Spotify style).
class OmniPalette {
  const OmniPalette._();

  static const Color brandViolet = Color(0xFF7C5CFF);
  static const Color brandPink = Color(0xFFFF4D8D);
  static const Color brandTeal = Color(0xFF2EE6C5);

  /// Boosts a dull artwork pixel into a luminous accent (saturation 0.55..0.9, value 0.92..1).
  static Color vivid(Color seed) {
    final hsl = HSLColor.fromColor(seed);
    final s = hsl.saturation.clamp(0.55, 0.92);
    final l = hsl.lightness.clamp(0.45, 0.62);
    return hsl.withSaturation(s).withLightness(l).toColor();
  }

  static Color shift(
    Color seed,
    double hueDelta, {
    double? saturation,
    double? lightness,
  }) {
    final hsl = HSLColor.fromColor(vivid(seed));
    return hsl
        .withHue((hsl.hue + hueDelta) % 360)
        .withSaturation(saturation ?? hsl.saturation)
        .withLightness(lightness ?? hsl.lightness)
        .toColor();
  }

  /// Three-stop aurora gradient derived from a seed.
  static List<Color> aurora(Color seed) {
    final primary = vivid(seed);
    return [
      primary,
      shift(primary, 42, saturation: 0.78, lightness: 0.5),
      shift(primary, -55, saturation: 0.55, lightness: 0.32),
    ];
  }

  static List<Color> brandAurora() => const [brandViolet, brandPink, brandTeal];

  static LinearGradient heroGradient(Color seed) => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [vivid(seed), shift(seed, 38), shift(seed, -42, lightness: 0.28)],
  );

  /// Soft radial glow placed behind screens.
  static List<Color> glow(Color seed) => [
    vivid(seed).withValues(alpha: 0.34),
    shift(seed, 40).withValues(alpha: 0.16),
    Colors.transparent,
  ];
}

/// Fixed sizes shared by cards, artwork and dock players.
class OmniSizes {
  const OmniSizes._();

  static const double sidebarWidth = 248;
  static const double nowPlayingPanelWidth = 332;
  static const double shelfCardMobile = 140;
  static const double shelfCardTablet = 150;
  static const double shelfCardDesktop = 168;
  static const double mobileDockHeight = 64;
  static const double desktopDockHeight = 76;
  static const double navBarHeight = 68;
}

/// Brand gradients shared by the wordmark, active pills and hero surfaces.
class OmniGradients {
  const OmniGradients._();

  /// Violet → teal brand sweep used by the logo mark and primary highlights.
  static LinearGradient brand(Color primary, Color secondary) {
    return LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [primary, secondary],
    );
  }

  /// Horizontal accent sweep for active progress lines and selected pills.
  static LinearGradient accent(Color primary, Color secondary) {
    return LinearGradient(
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
      colors: [primary, secondary],
    );
  }

  /// Soft diagonal wash for AMOLED fallbacks when artwork is unavailable.
  static LinearGradient ambientFallback(Color primary, Color secondary) {
    return LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        primary.withValues(alpha: 0.24),
        const Color(0xFF000000),
        secondary.withValues(alpha: 0.16),
      ],
    );
  }
}

/// Elevation-free shadow recipes (AMOLED surfaces stay flat, floating glass lifts softly).
class OmniShadows {
  const OmniShadows._();

  static List<BoxShadow> floating(Color tint, {bool dark = true}) {
    return [
      BoxShadow(
        color: Colors.black.withValues(alpha: dark ? 0.55 : 0.18),
        blurRadius: 24,
        spreadRadius: -6,
        offset: const Offset(0, 10),
      ),
      BoxShadow(
        color: tint.withValues(alpha: dark ? 0.16 : 0.10),
        blurRadius: 28,
        spreadRadius: -10,
        offset: const Offset(0, 4),
      ),
    ];
  }

  static List<BoxShadow> artworkGlow(Color tint, {bool dark = true}) {
    return [
      BoxShadow(
        color: tint.withValues(alpha: dark ? 0.22 : 0.16),
        blurRadius: 30,
        spreadRadius: -4,
        offset: const Offset(0, 14),
      ),
    ];
  }
}

/// Frosted glass container used by floating navigation pills, dock players and sheets.
class OmniGlass extends StatelessWidget {
  const OmniGlass({
    super.key,
    required this.child,
    this.margin,
    this.padding,
    this.borderRadius,
    this.blurSigma = 18,
    this.tintOpacity = 0.78,
    this.borderColor,
    this.shadows,
    this.color,
    this.gradient,
  });

  final Widget child;
  final EdgeInsetsGeometry? margin;
  final EdgeInsetsGeometry? padding;
  final BorderRadius? borderRadius;
  final double blurSigma;
  final double tintOpacity;
  final Color? borderColor;
  final List<BoxShadow>? shadows;
  final Color? color;
  final Gradient? gradient;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final radius = borderRadius ?? BorderRadius.circular(OmniRadii.xxl);
    final baseColor =
        color ??
        (isDark ? scheme.surface : scheme.surfaceContainerHigh).withValues(
          alpha: tintOpacity,
        );
    final glass = ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: gradient == null ? baseColor : null,
            gradient: gradient,
            borderRadius: radius,
            border: Border.all(
              color:
                  borderColor ??
                  (isDark
                      ? Colors.white.withValues(alpha: 0.09)
                      : Colors.black.withValues(alpha: 0.08)),
              width: 1,
            ),
          ),
          child: Padding(padding: padding ?? EdgeInsets.zero, child: child),
        ),
      ),
    );
    final withShadow = DecoratedBox(
      decoration: BoxDecoration(borderRadius: radius, boxShadow: shadows),
      child: glass,
    );
    if (margin == null) return withShadow;
    return Padding(padding: margin!, child: withShadow);
  }
}
