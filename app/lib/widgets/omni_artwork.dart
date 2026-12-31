import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// Unified cover art renderer for OmniMusic.
///
/// Supports remote `http(s)` artwork (with resize-on-decode and a soft fade-in),
/// local image files (`file://` URIs or absolute paths with an image extension)
/// and falls back to a branded gradient tile when no artwork is available.
class OmniArtwork extends StatelessWidget {
  const OmniArtwork({
    super.key,
    this.url,
    this.size = 48,
    this.radius = 12,
    this.fit = BoxFit.cover,
    this.fallbackIcon = Icons.music_note_rounded,
    this.heroTag,
  });

  final String? url;
  final double size;
  final double radius;
  final BoxFit fit;
  final IconData fallbackIcon;
  final Object? heroTag;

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
  }) {
    return OmniArtwork(size: size, radius: radius, fallbackIcon: icon);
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
          return Stack(fit: StackFit.expand, children: [placeholder, child]);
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
      child: SizedBox(width: size, height: size, child: content),
    );
    if (heroTag != null) {
      artwork = Hero(tag: heroTag!, child: artwork);
    }
    return Semantics(image: true, label: 'Обложка', child: artwork);
  }

  Widget _buildPlaceholder(BuildContext context, ColorScheme scheme) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.primary.withValues(alpha: 0.35),
            scheme.secondary.withValues(alpha: 0.22),
          ],
        ),
      ),
      alignment: Alignment.center,
      child: Icon(
        fallbackIcon,
        color: Colors.white70,
        size: (size * 0.42).clamp(14.0, 120.0),
      ),
    );
  }
}
