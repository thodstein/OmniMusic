import 'dart:io' show File;
import 'dart:ui' show ImageFilter;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_settings.dart';
import '../core/artwork_palette.dart';
import '../core/omni_tokens.dart';
import 'canvas_art_background.dart';

/// Full-bleed blurred artwork backdrop used on the Now Playing screen to give the app the
/// "album colour spills into the room" feel of top-tier music players (Yandex Music / Spotify).
///
/// It layers three elements:
/// 1. an animated aurora gradient derived from the current artwork palette (`artworkPaletteProvider`),
/// 2. the cover art itself, heavily blurred and cross-faded when the track changes,
/// 3. a soft-light aurora tint plus dark vignette/readability scrims.
///
/// It is purely decorative: it never intercepts pointers (`IgnorePointer`) and gracefully falls
/// back to an AMOLED-safe gradient from the theme when the artwork is unavailable or blocked.
class AmbientArtworkBackground extends ConsumerWidget {
  const AmbientArtworkBackground({
    super.key,
    this.artworkUrl,
    this.child,
    this.blurSigma = 64,
    this.opacity = 0.72,
    this.bottomScrim = true,
  });

  final String? artworkUrl;
  final Widget? child;
  final double blurSigma;
  final double opacity;
  final bool bottomScrim;

  bool get _isRemote {
    final url = artworkUrl?.trim() ?? '';
    return url.startsWith('http://') || url.startsWith('https://');
  }

  String? get _localPath {
    final raw = artworkUrl?.trim() ?? '';
    if (raw.isEmpty) return null;
    final lower = raw.toLowerCase();
    if (lower.startsWith('file://')) {
      try {
        return Uri.parse(raw).toFilePath();
      } catch (_) {
        return null;
      }
    }
    if (lower.contains('://')) return null;
    final isAbsolute =
        RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(raw) || raw.startsWith('/');
    return isAbsolute ? raw : null;
  }

  Widget _buildArtwork(int cacheWidth) {
    if (_isRemote) {
      return Image.network(
        artworkUrl!.trim(),
        fit: BoxFit.cover,
        gaplessPlayback: true,
        cacheWidth: cacheWidth,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      );
    }
    final local = _localPath;
    if (local != null) {
      return Image.file(
        File(local),
        fit: BoxFit.cover,
        gaplessPlayback: true,
        cacheWidth: cacheWidth,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _animatedSeed(
    BuildContext context, {
    required Color seed,
    required Widget Function(Color color) builder,
  }) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (reduceMotion) return builder(seed);
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: seed),
      duration: OmniMotion.slow,
      curve: OmniMotion.standard,
      builder: (context, animated, _) => builder(animated ?? seed),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final content = child;
    final hasArtwork = _isRemote || _localPath != null;
    // When the current track has no cover, ignore a stale palette colour from the previous
    // track and stay on the theme seed instead.
    final palette = ref.watch(artworkPaletteProvider);
    final seed = (hasArtwork ? palette : null) ?? scheme.primary;
    final canvasArt = ref.watch(
      appSettingsProvider.select((settings) => settings.canvasArt),
    );
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final media = MediaQuery.of(context);
    final cacheWidth = (media.size.width * media.devicePixelRatio / 4)
        .round()
        .clamp(128, 512);
    final artworkKey = artworkUrl?.trim() ?? '';

    return Stack(
      fit: StackFit.expand,
      children: [
        // AMOLED-safe base: pure black.
        const IgnorePointer(child: ColoredBox(color: Color(0xFF000000))),
        // Base wash derived from the artwork palette: either the optional generative
        // «Canvas-арт» backdrop or the classic aurora gradient wash (default).
        if (canvasArt)
          Positioned.fill(
            child: IgnorePointer(child: CanvasArtBackground(seed: seed)),
          )
        else
          Positioned.fill(
            child: IgnorePointer(
              child: _animatedSeed(
                context,
                seed: seed,
                builder: (color) {
                  final aurora = OmniPalette.aurora(color);
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: OmniGradients.ambientFallback(
                            aurora[0],
                            aurora[1],
                          ),
                        ),
                      ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            stops: const [0.0, 0.48, 1.0],
                            colors: [
                              aurora[0].withValues(alpha: 0.46),
                              aurora[1].withValues(alpha: 0.26),
                              aurora[2].withValues(alpha: 0.22),
                            ],
                          ),
                        ),
                      ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: RadialGradient(
                            center: const Alignment(-0.35, -0.55),
                            radius: 0.95,
                            colors: OmniPalette.glow(color),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        if (hasArtwork)
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedSwitcher(
                duration: reduceMotion ? Duration.zero : OmniMotion.slow,
                switchInCurve: OmniMotion.standard,
                switchOutCurve: OmniMotion.standard,
                layoutBuilder: (currentChild, previousChildren) => Stack(
                  fit: StackFit.expand,
                  alignment: Alignment.center,
                  children: [...previousChildren, ?currentChild],
                ),
                child: KeyedSubtree(
                  key: ValueKey<String>(artworkKey),
                  child: Opacity(
                    opacity: opacity.clamp(0.0, 1.0),
                    child: ImageFiltered(
                      imageFilter: ImageFilter.blur(
                        sigmaX: blurSigma,
                        sigmaY: blurSigma,
                        tileMode: TileMode.decal,
                      ),
                      child: SizedBox.expand(child: _buildArtwork(cacheWidth)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        // Blend a luminous aurora tint over the blurred cover so the art picks up the
        // palette colour instead of washing out into grey.
        if (hasArtwork)
          Positioned.fill(
            child: IgnorePointer(
              child: _animatedSeed(
                context,
                seed: seed,
                builder: (color) =>
                    CustomPaint(painter: _AuroraBlendPainter(seed: color)),
              ),
            ),
          ),
        // Readability scrims: dark top fade so app bars stay legible and a heavier
        // bottom fade when the layout places controls over the artwork.
        if (hasArtwork)
          const IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x66000000),
                    Color(0x1F000000),
                    Color(0x33000000),
                  ],
                  stops: [0.0, 0.42, 1.0],
                ),
              ),
            ),
          ),
        if (bottomScrim)
          const IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x00000000),
                    Color(0x99000000),
                    Color(0xF2000000),
                  ],
                  stops: [0.0, 0.58, 1.0],
                ),
              ),
            ),
          ),
        // Dark vignette around the edges for a cinematic, immersive frame.
        const Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  radius: 0.95,
                  colors: [
                    Color(0x00000000),
                    Color(0x26000000),
                    Color(0x8A000000),
                  ],
                  stops: [0.58, 0.84, 1.0],
                ),
              ),
            ),
          ),
        ),
        ?content,
      ],
    );
  }
}

/// Soft-light aurora tint + screen glow drawn over the blurred cover art.
class _AuroraBlendPainter extends CustomPainter {
  const _AuroraBlendPainter({required this.seed});

  final Color seed;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final aurora = OmniPalette.aurora(seed);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            aurora[0].withValues(alpha: 0.52),
            aurora[1].withValues(alpha: 0.28),
            aurora[2].withValues(alpha: 0.46),
          ],
          stops: const [0.0, 0.5, 1.0],
        ).createShader(rect)
        ..blendMode = BlendMode.softLight,
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(0, -0.5),
          radius: 0.9,
          colors: [aurora[0].withValues(alpha: 0.28), Colors.transparent],
        ).createShader(rect)
        ..blendMode = BlendMode.screen,
    );
  }

  @override
  bool shouldRepaint(covariant _AuroraBlendPainter oldDelegate) =>
      oldDelegate.seed != seed;
}
