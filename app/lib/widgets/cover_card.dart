import 'package:material_ui/material_ui.dart';

import 'omni_artwork.dart';

/// Vertical poster-style card (artwork + title + subtitle) used by home shelves, playlists and
/// radio grids. Adds a floating play pill and gentle hover lift for a polished feel.
class CoverCard extends StatefulWidget {
  const CoverCard({
    super.key,
    required this.title,
    this.subtitle,
    this.coverUrl,
    this.size = 156,
    this.radius = 18,
    this.fallbackIcon = Icons.music_note_rounded,
    this.onTap,
    this.onPlay,
    this.badge,
    this.showPlayBadge = true,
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

  @override
  State<CoverCard> createState() => _CoverCardState();
}

class _CoverCardState extends State<CoverCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final play = widget.onPlay ?? widget.onTap;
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
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              child: InkWell(
                borderRadius: BorderRadius.circular(widget.radius),
                onTap: widget.onTap,
                child: Stack(
                  children: [
                    OmniArtwork(
                      url: widget.coverUrl,
                      size: widget.size,
                      radius: widget.radius,
                      fallbackIcon: widget.fallbackIcon,
                    ),
                    if (widget.badge != null)
                      Positioned(
                        left: 8,
                        top: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.62),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            widget.badge!,
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    if (widget.showPlayBadge && play != null)
                      Positioned(
                        right: 10,
                        bottom: 10,
                        child: AnimatedOpacity(
                          opacity: _hover || widget.onPlay == null ? 1 : 0.92,
                          duration: const Duration(milliseconds: 140),
                          child: Material(
                            color: scheme.primary,
                            shape: const CircleBorder(),
                            elevation: _hover ? 6 : 2,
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
                  ],
                ),
              ),
            ),
            const SizedBox(height: 9),
            Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                height: 1.2,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
            if (widget.subtitle != null && widget.subtitle!.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                widget.subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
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
      padding: const EdgeInsets.fromLTRB(20, 18, 12, 10),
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
