import 'package:material_ui/material_ui.dart';

import '../core/omni_tokens.dart';
import 'omni_artwork.dart';

/// Compact list row used by search/library/radio/queue surfaces.
///
/// Shows rounded artwork, title + artist line, optional metadata chips, a duration label and
/// trailing actions. Wears a soft hover/selected treatment so dense lists still feel tactile.
class MediaTile extends StatefulWidget {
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
  State<MediaTile> createState() => _MediaTileState();
}

class _MediaTileState extends State<MediaTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final visibleBadges = widget.badges.take(3).toList();
    final highlighted = widget.highlighted;
    final active = highlighted || _hover;
    final background = highlighted
        ? scheme.primary.withValues(alpha: 0.14)
        : _hover
        ? (isDark
              ? Colors.white.withValues(alpha: 0.055)
              : scheme.surfaceContainerHigh)
        : scheme.surfaceContainerLow.withValues(alpha: isDark ? 0.55 : 0.85);
    final borderColor = highlighted
        ? scheme.primary.withValues(alpha: 0.42)
        : _hover
        ? scheme.primary.withValues(alpha: 0.22)
        : scheme.outlineVariant.withValues(alpha: 0.18);
    final radius = BorderRadius.circular(OmniRadii.lg);
    final onTap = widget.onTap;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Semantics(
        button: onTap != null,
        label: '${widget.title}, ${widget.subtitle}',
        child: MouseRegion(
          cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: AnimatedContainer(
            duration: OmniMotion.fast,
            curve: OmniMotion.emphasized,
            decoration: BoxDecoration(
              color: background,
              borderRadius: radius,
              border: Border.all(color: borderColor, width: active ? 1 : 0.6),
              boxShadow: highlighted
                  ? [
                      BoxShadow(
                        color: scheme.primary.withValues(alpha: 0.14),
                        blurRadius: 16,
                        spreadRadius: -6,
                        offset: const Offset(0, 6),
                      ),
                    ]
                  : null,
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: radius,
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  child: Row(
                    children: [
                      OmniArtwork(
                        url: widget.coverUrl,
                        size: 52,
                        radius: OmniRadii.md + 2,
                        fallbackIcon: widget.leadingIcon,
                        fallbackLabel: widget.title,
                      ),
                      const SizedBox(width: OmniSpace.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              widget.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                letterSpacing: -0.1,
                                color: highlighted
                                    ? scheme.primary
                                    : scheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              widget.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: 12.5,
                              ),
                            ),
                            if (visibleBadges.isNotEmpty) ...[
                              const SizedBox(height: OmniSpace.xs),
                              Wrap(
                                spacing: OmniSpace.xs,
                                runSpacing: OmniSpace.xxs,
                                children: [
                                  for (var i = 0; i < visibleBadges.length; i++)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: i == 0
                                            ? scheme.primary.withValues(
                                                alpha: 0.14,
                                              )
                                            : scheme.onSurface.withValues(
                                                alpha: 0.06,
                                              ),
                                        borderRadius: BorderRadius.circular(
                                          OmniRadii.xs,
                                        ),
                                        border: Border.all(
                                          color: i == 0
                                              ? scheme.primary.withValues(
                                                  alpha: 0.3,
                                                )
                                              : Colors.transparent,
                                        ),
                                      ),
                                      child: Text(
                                        visibleBadges[i],
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                          color: i == 0
                                              ? scheme.primary
                                              : scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (widget.trailingText != null) ...[
                        const SizedBox(width: OmniSpace.sm),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: OmniSpace.xs,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.onSurface.withValues(alpha: 0.05),
                            borderRadius: BorderRadius.circular(OmniRadii.xs),
                          ),
                          child: Text(
                            widget.trailingText!,
                            style: TextStyle(
                              color: scheme.onSurfaceVariant.withValues(
                                alpha: 0.9,
                              ),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ],
                      ?widget.trailing,
                      if (onTap != null) ...[
                        const SizedBox(width: OmniSpace.sm),
                        AnimatedContainer(
                          duration: OmniMotion.fast,
                          curve: OmniMotion.emphasized,
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: scheme.primary.withValues(
                              alpha: active ? 0.24 : 0.10,
                            ),
                            border: Border.all(
                              color: scheme.primary.withValues(
                                alpha: active ? 0.45 : 0.16,
                              ),
                            ),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            Icons.play_arrow_rounded,
                            color: scheme.primary,
                            size: 20,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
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
