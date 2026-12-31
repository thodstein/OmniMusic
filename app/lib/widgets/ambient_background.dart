import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

/// Full-bleed blurred artwork backdrop used on the Now Playing screen and desktop shell to give
/// the app the "album colour spills into the room" feel of top-tier music players.
///
/// It is purely decorative: it never intercepts pointers (`IgnorePointer`) and gracefully falls
/// back to a soft gradient from the theme when the artwork is unavailable or blocked.
class AmbientArtworkBackground extends StatelessWidget {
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

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = child;
    final image = _isRemote
        ? Image.network(
            artworkUrl!.trim(),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          )
        : const SizedBox.shrink();
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  scheme.primary.withValues(alpha: 0.30),
                  const Color(0xFF000000),
                  scheme.secondary.withValues(alpha: 0.20),
                ],
              ),
            ),
          ),
        ),
        if (_isRemote)
          IgnorePointer(
            child: Opacity(
              opacity: opacity,
              child: ImageFiltered(
                imageFilter: ImageFilter.blur(
                  sigmaX: blurSigma,
                  sigmaY: blurSigma,
                  tileMode: TileMode.decal,
                ),
                child: image,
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
                    Color(0x55000000),
                    Color(0xAA000000),
                    Color(0xF2000000),
                  ],
                  stops: [0.0, 0.55, 1.0],
                ),
              ),
            ),
          ),
        ?content,
      ],
    );
  }
}
