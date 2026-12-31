import 'package:material_ui/material_ui.dart';

import '../core/omni_tokens.dart';
import 'omni_artwork.dart';

/// Vertical poster-style card (artwork + title + subtitle) used by home shelves, playlists and
/// radio grids. Adds a floating play FAB, gentle hover lift and a gradient monogram fallback
/// (layout cues from MusicPod's `audio_card`, implemented independently).
class CoverCard extends StatefulWidget {
  const CoverCard({
    super.key,
    required this.title,
    this.subtitle,
    this.coverUrl,
    this.size = OmniSizes.shelfCardTablet,
    this.radius = 18,
    this.fallbackIcon = Icons.music_note_rounded,
    this.onTap,
    this.onPlay,
    this.badge,
    this.showPlayBadge = true,
    this.heroTag,
  });

  final String title;
  final String? subtitle;
  final String? coverUrl;
  final double size;
  final double radius;
  final IconData fallbackIcon;
  final VoidCallback? onTap;
  final VoidCallback? onPlay;
  final String? badge;
  final bool showPlayBadge;
  final Object? heroTag;

  @override
  State<CoverCard> createState() => _CoverCardState();
}

class _CoverCardState extends State<CoverCard> {
  bool _hover = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final play = widget.onPlay ?? widget.onTap;
    final radius = BorderRadius.circular(widget.radius);
    final highlighted = _hover || _focused;
    final cardSurface = isDark
        ? Colors.white.withValues(alpha: highlighted ? 0.07 : 0.035)
        : scheme.surfaceContainerLow;
    return MouseRegion(
      cursor: widget.onTap != null
          ? SystemMouseCursors.click
          : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: SizedBox(
        width: widget.size,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedScale(
              scale: _hover ? 1.025 : 1.0,
              duration: OmniMotion.fast,
              curve: OmniMotion.emphasized,
              child: AnimatedContainer(
                duration: OmniMotion.fast,
                curve: OmniMotion.emphasized,
                decoration: BoxDecoration(
                  color: cardSurface,
                  borderRadius: radius,
                  border: Border.all(
                    color: highlighted
                        ? scheme.primary.withValues(alpha: 0.45)
                        : scheme.outlineVariant,
                    width: 1,
                  ),
                  boxShadow: highlighted
                      ? OmniShadows.floating(scheme.primary, dark: isDark)
                      : null,
                ),
                padding: const EdgeInsets.all(5),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(
                      (widget.radius - 5).clamp(0.0, widget.radius),
                    ),
                    onTap: widget.onTap,
                    onFocusChange: (value) => setState(() => _focused = value),
                    child: Stack(
                      children: [
                        OmniArtwork(
                          url: widget.coverUrl,
                          size: widget.size - 10,
                          radius: (widget.radius - 5).clamp(0.0, widget.radius),
                          fallbackIcon: widget.fallbackIcon,
                          fallbackLabel: widget.title,
                          heroTag: widget.heroTag,
                        ),
                        if (widget.badge != null)
                          Positioned(
                            left: 8,
                            top: 8,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: OmniSpace.sm,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.66),
                                borderRadius: BorderRadius.circular(
                                  OmniRadii.sm,
                                ),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.12),
                                ),
                              ),
                              child: Text(
                                widget.badge!,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        if (widget.showPlayBadge && play != null)
                          Positioned(
                            right: 8,
                            bottom: 8,
                            child: AnimatedScale(
                              scale: highlighted ? 1.08 : 1.0,
                              duration: OmniMotion.fast,
                              curve: OmniMotion.emphasized,
                              child: AnimatedOpacity(
                                opacity: highlighted ? 1 : 0.9,
                                duration: OmniMotion.fast,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    boxShadow: [
                                      BoxShadow(
                                        color: scheme.primary.withValues(
                                          alpha: 0.45,
                                        ),
                                        blurRadius: 16,
                                        spreadRadius: -2,
                                        offset: const Offset(0, 4),
                                      ),
                                    ],
                                  ),
                                  child: Material(
                                    color: scheme.primary,
                                    shape: const CircleBorder(),
                                    clipBehavior: Clip.antiAlias,
                                    child: InkWell(
                                      customBorder: const CircleBorder(),
                                      onTap: play,
                                      child: Padding(
                                        padding: const EdgeInsets.all(9),
                                        child: Icon(
                                          Icons.play_arrow_rounded,
                                          color: scheme.onPrimary,
                                          size: 22,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: OmniSpace.sm),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: OmniSpace.xxs),
              child: Text(
                widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  height: 1.2,
                  letterSpacing: -0.1,
                  color: scheme.onSurface,
                ),
              ),
            ),
            if (widget.subtitle != null && widget.subtitle!.isNotEmpty) ...[
              const SizedBox(height: 2),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: OmniSpace.xxs),
                child: Text(
                  widget.subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Section heading with an optional trailing action (e.g. «Все»).
class ShelfHeader extends StatelessWidget {
  const ShelfHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final String? subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        OmniSpace.xl,
        OmniSpace.lg + 2,
        OmniSpace.md,
        OmniSpace.sm + 2,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                    color: scheme.onSurface,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (actionLabel != null && onAction != null)
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 32),
                foregroundColor: scheme.primary,
              ),
              child: Text(
                actionLabel!,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
        ],
      ),
    );
  }
}
