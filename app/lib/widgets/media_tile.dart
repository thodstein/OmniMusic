import 'package:material_ui/material_ui.dart';

import 'omni_artwork.dart';

/// Compact list row used by search/library/radio/queue surfaces.
class MediaTile extends StatelessWidget {
  const MediaTile({
    super.key,
    required this.title,
    required this.subtitle,
    this.badges = const [],
    this.leadingIcon = Icons.music_note_rounded,
    this.coverUrl,
    this.trailingText,
    this.trailing,
    this.onTap,
    this.highlighted = false,
  });

  final String title;
  final String subtitle;
  final List<String> badges;
  final IconData leadingIcon;
  final String? coverUrl;
  final String? trailingText;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final visibleBadges = badges.take(3).toList();
    final background = highlighted
        ? scheme.primary.withValues(alpha: 0.12)
        : scheme.surfaceContainerLow.withValues(alpha: 0.55);
    final border = highlighted
        ? BorderSide(color: scheme.primary.withValues(alpha: 0.35), width: 1)
        : BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.16),
            width: 0.5,
          );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Semantics(
        button: onTap != null,
        label: '$title, $subtitle',
        child: Material(
          color: background,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: border,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                children: [
                  OmniArtwork(
                    url: coverUrl,
                    size: 52,
                    radius: 12,
                    fallbackIcon: leadingIcon,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 12.5,
                          ),
                        ),
                        if (visibleBadges.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              for (final badge in visibleBadges)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: scheme.onSurface.withValues(
                                      alpha: 0.06,
                                    ),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    badge,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (trailingText != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      trailingText!,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
                        fontSize: 12,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                  ?trailing,
                  if (onTap != null) ...[
                    const SizedBox(width: 4),
                    Icon(Icons.play_arrow_rounded, color: scheme.primary),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String formatDuration(Duration duration) {
  final total = duration.inSeconds;
  final negative = total < 0;
  final abs = total.abs();
  final hours = abs ~/ 3600;
  final minutes = (abs % 3600) ~/ 60;
  final seconds = abs % 60;
  final core = hours > 0
      ? '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}'
      : '$minutes:${seconds.toString().padLeft(2, '0')}';
  return negative ? '-$core' : core;
}
