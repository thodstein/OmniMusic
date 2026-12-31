import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/artwork_palette.dart';
import '../core/omni_tokens.dart';

/// Dynamic full-screen backdrop painted behind every shell surface. It shifts towards the
/// dominant colour of the current artwork (Yandex Music / Spotify style) with a soft brand
/// aurora fallback when nothing is playing.
class AuroraBackdrop extends ConsumerWidget {
  const AuroraBackdrop({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final seed = ref.watch(artworkPaletteProvider) ?? OmniPalette.brandViolet;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colors = isDark
        ? OmniPalette.glow(seed)
        : [
            OmniPalette.vivid(seed).withValues(alpha: 0.20),
            OmniPalette.shift(seed, 40).withValues(alpha: 0.10),
            Colors.transparent,
          ];
    return IgnorePointer(
      child: AnimatedContainer(
        duration: OmniMotion.slow,
        curve: OmniMotion.standard,
        decoration: BoxDecoration(
          color: isDark ? Colors.black : null,
          gradient: RadialGradient(
            center: const Alignment(-0.85, -1.05),
            radius: 1.35,
            colors: colors,
            stops: const [0.0, 0.45, 1.0],
          ),
        ),
      ),
    );
  }
}
