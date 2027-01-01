import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_settings.dart';
import '../core/omni_tokens.dart';

/// Consistent section heading used by Home, Library and Search surfaces.
///
/// Renders a bold title, an optional muted subtitle and an optional trailing
/// "Показать все" style action. Paddings come from [OmniSpace] so every
/// discovery surface aligns on the same rhythm.
class OmniSectionHeader extends StatelessWidget {
  const OmniSectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.actionLabel,
    this.onAction,
    this.ribbon = false,
    this.padding = const EdgeInsets.fromLTRB(
      OmniSpace.xxl,
      OmniSpace.xl,
      OmniSpace.md,
      OmniSpace.sm,
    ),
  });

  final String title;
  final String? subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  /// Adds the soft gradient ribbon accent behind the title block.
  final bool ribbon;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasSubtitle = subtitle != null && subtitle!.isNotEmpty;
    final content = Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (ribbon) ...[
          Container(
            key: ValueKey('shelf-ribbon-$title'),
            width: 5,
            height: hasSubtitle ? 38 : 22,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(OmniRadii.pill),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  scheme.primary,
                  scheme.secondary.withValues(alpha: 0.72),
                ],
              ),
              boxShadow: [
                BoxShadow(
                  color: scheme.primary.withValues(alpha: 0.35),
                  blurRadius: 10,
                  spreadRadius: -2,
                ),
              ],
            ),
          ),
          const SizedBox(width: OmniSpace.sm + 2),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.2,
                  color: scheme.onSurface,
                ),
              ),
              if (hasSubtitle) ...[
                const SizedBox(height: OmniSpace.xxs),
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
              padding: const EdgeInsets.symmetric(
                horizontal: OmniSpace.sm,
                vertical: OmniSpace.xxs,
              ),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              foregroundColor: scheme.primary,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  actionLabel!,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: OmniSpace.xxs),
                const Icon(Icons.chevron_right_rounded, size: 18),
              ],
            ),
          ),
      ],
    );
    final body = ribbon
        ? Stack(
            children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(OmniRadii.lg),
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          scheme.primary.withValues(alpha: 0.10),
                          scheme.secondary.withValues(alpha: 0.03),
                          Colors.transparent,
                        ],
                        stops: const [0.0, 0.55, 1.0],
                      ),
                    ),
                  ),
                ),
              ),
              content,
            ],
          )
        : content;
    return Padding(padding: padding, child: body);
  }
}

/// Horizontal shelf widget: shared header + scrollable row of cards.
class OmniSectionShelf extends StatelessWidget {
  const OmniSectionShelf({
    super.key,
    required this.title,
    this.subtitle,
    this.actionLabel,
    this.onAction,
    required this.height,
    required this.itemCount,
    required this.itemBuilder,
    this.horizontalPadding = OmniSpace.xxl,
    this.spacing = OmniSpace.md,
    this.ribbon,
  });

  final String title;
  final String? subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;
  final double height;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double horizontalPadding;
  final double spacing;

  /// Ribbon accent override; `null` follows the persisted `ribbonShelves` setting.
  final bool? ribbon;

  static bool _hasProviderScope(BuildContext context) {
    try {
      ProviderScope.containerOf(context, listen: false);
      return true;
    } catch (_) {
      return false;
    }
  }

  Widget _buildShelf(BuildContext context, bool ribbonEnabled) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        OmniSectionHeader(
          title: title,
          subtitle: subtitle,
          actionLabel: actionLabel,
          onAction: onAction,
          ribbon: ribbonEnabled,
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            OmniSpace.xl,
            horizontalPadding - OmniSpace.sm,
            OmniSpace.sm,
          ),
        ),
        SizedBox(
          height: height,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
            itemCount: itemCount,
            separatorBuilder: (context, index) => SizedBox(width: spacing),
            itemBuilder: itemBuilder,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final explicit = ribbon;
    if (explicit != null) return _buildShelf(context, explicit);
    if (!_hasProviderScope(context)) return _buildShelf(context, true);
    return Consumer(
      builder: (context, ref, _) =>
          _buildShelf(context, ref.watch(appSettingsProvider).ribbonShelves),
    );
  }
}

/// Sliver wrapper around [OmniSectionShelf].
class OmniSliverShelf extends StatelessWidget {
  const OmniSliverShelf({
    super.key,
    required this.title,
    this.subtitle,
    this.actionLabel,
    this.onAction,
    required this.height,
    required this.itemCount,
    required this.itemBuilder,
    this.horizontalPadding = OmniSpace.xxl,
    this.spacing = OmniSpace.md,
    this.ribbon,
  });

  final String title;
  final String? subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;
  final double height;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double horizontalPadding;
  final double spacing;

  /// Ribbon accent override; `null` follows the persisted `ribbonShelves` setting.
  final bool? ribbon;

  @override
  Widget build(BuildContext context) {
    return SliverToBoxAdapter(
      child: OmniSectionShelf(
        title: title,
        subtitle: subtitle,
        actionLabel: actionLabel,
        onAction: onAction,
        height: height,
        itemCount: itemCount,
        itemBuilder: itemBuilder,
        horizontalPadding: horizontalPadding,
        spacing: spacing,
        ribbon: ribbon,
      ),
    );
  }
}

/// Static (settle-safe) skeleton block matching the surface palette.
class OmniSkeleton extends StatelessWidget {
  const OmniSkeleton({
    super.key,
    this.width,
    required this.height,
    this.radius = OmniRadii.md,
  });

  final double? width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final color = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : theme.colorScheme.onSurface.withValues(alpha: 0.06);
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

/// Skeleton list mimicking [MediaTile] rows while results are loading.
class OmniSkeletonList extends StatelessWidget {
  const OmniSkeletonList({
    super.key,
    this.itemCount = 5,
    this.padding = const EdgeInsets.symmetric(horizontal: OmniSpace.xl),
  });

  final int itemCount;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Column(
        children: [
          for (var i = 0; i < itemCount; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: OmniSpace.md),
              child: Row(
                children: [
                  const OmniSkeleton(
                    width: 52,
                    height: 52,
                    radius: OmniRadii.md,
                  ),
                  const SizedBox(width: OmniSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const OmniSkeleton(height: 14, radius: OmniRadii.xs),
                        const SizedBox(height: OmniSpace.sm),
                        FractionallySizedBox(
                          widthFactor: 0.55,
                          child: const OmniSkeleton(
                            height: 11,
                            radius: OmniRadii.xs,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: OmniSpace.md),
                  const OmniSkeleton(
                    width: 36,
                    height: 11,
                    radius: OmniRadii.xs,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Horizontal shelf placeholder with card-sized skeletons.
class OmniShelfSkeleton extends StatelessWidget {
  const OmniShelfSkeleton({
    super.key,
    this.title,
    this.itemCount = 5,
    this.cardSize = 150,
    this.horizontalPadding = OmniSpace.xxl,
  });

  final String? title;
  final int itemCount;
  final double cardSize;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title != null)
          OmniSectionHeader(
            title: title!,
            padding: EdgeInsets.fromLTRB(
              horizontalPadding,
              OmniSpace.xl,
              horizontalPadding,
              OmniSpace.sm,
            ),
          ),
        SizedBox(
          height: cardSize + 48,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
            itemCount: itemCount,
            separatorBuilder: (context, index) =>
                const SizedBox(width: OmniSpace.md),
            itemBuilder: (context, index) => SizedBox(
              width: cardSize,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  OmniSkeleton(
                    width: cardSize,
                    height: cardSize,
                    radius: OmniRadii.xl,
                  ),
                  const SizedBox(height: OmniSpace.sm),
                  const OmniSkeleton(height: 12, radius: OmniRadii.xs),
                  const SizedBox(height: OmniSpace.xs),
                  FractionallySizedBox(
                    widthFactor: 0.6,
                    child: const OmniSkeleton(height: 10, radius: OmniRadii.xs),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
