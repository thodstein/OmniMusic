import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/l10n.dart';

/// Unified cover art renderer for OmniMusic.
///
/// Supports remote `http(s)` artwork (with resize-on-decode and a soft fade-in),
/// local image files (`file://` URIs or absolute paths with an image extension)
/// and falls back to a branded gradient tile (monogram when [fallbackLabel] is set,
/// otherwise [fallbackIcon]) when no artwork is available.
class OmniArtwork extends StatelessWidget {
  const OmniArtwork({
    super.key,
    this.url,
    this.size = 48,
    this.radius = 12,
    this.fit = BoxFit.cover,
    this.fallbackIcon = Icons.music_note_rounded,
    this.heroTag,
    this.fallbackLabel,
  });

  final String? url;
  final double size;
  final double radius;
  final BoxFit fit;
  final IconData fallbackIcon;
  final Object? heroTag;

  /// Optional title used to render a monogram on the gradient fallback.
  final String? fallbackLabel;

  static const _imageExtensions = [
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.gif',
    '.bmp',
  ];

  /// Public placeholder helper for surfaces that only need the branded tile.
  static Widget placeholder(
    BuildContext context, {
    double size = 48,
    double radius = 12,
    IconData icon = Icons.music_note_rounded,
    String? label,
  }) {
    return OmniArtwork(
      size: size,
      radius: radius,
      fallbackIcon: icon,
      fallbackLabel: label,
    );
  }

  static String? _localFilePath(String value) {
    final lower = value.toLowerCase();
    if (lower.startsWith('file://')) {
      try {
        return Uri.parse(value).toFilePath();
      } catch (_) {
        return null;
      }
    }
    if (lower.contains('://')) return null;
    final isAbsolute =
        RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(value) || value.startsWith('/');
    if (!isAbsolute) return null;
    if (!_imageExtensions.any(lower.endsWith)) return null;
    return value;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final raw = url?.trim();
    final placeholder = _buildPlaceholder(context, scheme);
    Widget content;
    if (raw == null || raw.isEmpty) {
      content = placeholder;
    } else if (raw.startsWith('http://') || raw.startsWith('https://')) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final cacheWidth = (size * dpr).round().clamp(1, 2048);
      content = Image.network(
        raw,
        fit: fit,
        width: size,
        height: size,
        cacheWidth: cacheWidth,
        gaplessPlayback: true,
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
          if (wasSynchronouslyLoaded) return child;
          return AnimatedOpacity(
            opacity: frame == null ? 0 : 1,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
            child: child,
          );
        },
        loadingBuilder: (context, child, progress) {
          if (progress == null) return child;
          return Stack(
            fit: StackFit.expand,
            children: [
              placeholder,
              AnimatedOpacity(
                opacity:
                    (progress.expectedTotalBytes != null &&
                        progress.expectedTotalBytes! > 0)
                    ? (progress.cumulativeBytesLoaded /
                              progress.expectedTotalBytes!)
                          .clamp(0.0, 1.0)
                    : 0.25,
                duration: const Duration(milliseconds: 160),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        scheme.primary.withValues(alpha: 0.10),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
        errorBuilder: (context, error, stackTrace) => placeholder,
      );
    } else {
      final localPath = _localFilePath(raw);
      if (localPath == null) {
        content = placeholder;
      } else {
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final cacheWidth = (size * dpr).round().clamp(1, 2048);
        content = Image.file(
          File(localPath),
          fit: fit,
          width: size,
          height: size,
          cacheWidth: cacheWidth,
          gaplessPlayback: true,
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            if (wasSynchronouslyLoaded) return child;
            return AnimatedOpacity(
              opacity: frame == null ? 0 : 1,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              child: child,
            );
          },
          errorBuilder: (context, error, stackTrace) => placeholder,
        );
      }
    }

    Widget artwork = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          fit: StackFit.expand,
          children: [if (raw != null && raw.isNotEmpty) placeholder, content],
        ),
      ),
    );
    if (heroTag != null) {
      artwork = Hero(tag: heroTag!, child: artwork);
    }
    return Semantics(image: true, label: context.tr('Обложка'), child: artwork);
  }

  Widget _buildPlaceholder(BuildContext context, ColorScheme scheme) {
    final label = fallbackLabel?.trim() ?? '';
    final hasLabel = label.isNotEmpty;
    final monogram = hasLabel
        ? String.fromCharCode(label.runes.first).toUpperCase()
        : '';
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(
              scheme.primary,
              scheme.secondary,
              0.15,
            )!.withValues(alpha: 0.52),
            Color.alphaBlend(
              scheme.secondary.withValues(alpha: 0.32),
              const Color(0xFF0B1018),
            ),
          ],
        ),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      alignment: Alignment.center,
      child: hasLabel
          ? Text(
              monogram,
              style: TextStyle(
                fontSize: (size * 0.4).clamp(16.0, 96.0),
                fontWeight: FontWeight.w800,
                height: 1,
                color: Colors.white.withValues(alpha: 0.92),
              ),
            )
          : Icon(
              fallbackIcon,
              color: Colors.white70,
              size: (size * 0.42).clamp(14.0, 120.0),
            ),
    );
  }
}
