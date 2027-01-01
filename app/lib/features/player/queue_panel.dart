import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../widgets/media_tile.dart';
import '../../widgets/omni_artwork.dart';
import 'player_controller.dart';

/// Interactive playback queue: drag to reorder, tap to jump, remove single entries, shuffle
/// the order and clear the whole queue. All mutations go through [PlayerController] helpers.
///
/// When [height] is provided the list scrolls inside that bounded height (mobile player tab);
/// otherwise the panel fills its parent constraints (wide right-hand pane).
class QueuePanel extends ConsumerStatefulWidget {
  const QueuePanel({super.key, this.height});

  final double? height;

  @override
  ConsumerState<QueuePanel> createState() => _QueuePanelState();
}

class _QueuePanelState extends ConsumerState<QueuePanel> {
  static const double _rowExtent = 62;

  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _scrollToCurrent(int currentIndex) {
    if (currentIndex < 0 || !_scroll.hasClients) return;
    final position = _scroll.position;
    final target = (currentIndex * _rowExtent).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    unawaited(
      _scroll.animateTo(
        target,
        duration: OmniMotion.normal,
        curve: OmniMotion.emphasized,
      ),
    );
  }

  /// Opens the full queue in a scrollable sheet (the compact player tab caps its height).
  void _openFullQueue() {
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0B0F17),
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(OmniRadii.hero),
            ),
          ),
          padding: const EdgeInsets.fromLTRB(
            OmniSpace.md,
            OmniSpace.lg,
            OmniSpace.md,
            OmniSpace.md,
          ),
          child: SafeArea(
            top: false,
            child: SizedBox(
              height: MediaQuery.sizeOf(sheetContext).height * 0.68,
              child: const QueuePanel(),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = ref.watch(playerControllerProvider);
    final controller = ref.read(playerControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final queue = player.queue;

    final list = queue.isEmpty
        ? Padding(
            padding: const EdgeInsets.symmetric(vertical: OmniSpace.xxl),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.queue_music_rounded,
                    size: 30,
                    color: Colors.white.withValues(alpha: 0.42),
                  ),
                  const SizedBox(height: OmniSpace.sm),
                  Text(
                    context.tr('Очередь пуста'),
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.60),
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
          )
        : ReorderableListView.builder(
            key: const PageStorageKey('player-queue-list'),
            scrollController: _scroll,
            padding: const EdgeInsets.only(bottom: OmniSpace.xs),
            buildDefaultDragHandles: false,
            itemExtent: _rowExtent,
            itemCount: queue.length,
            onReorderItem: controller.reorderQueue,
            proxyDecorator: (child, index, animation) =>
                Material(color: Colors.transparent, child: child),
            itemBuilder: (context, index) {
              final item = queue[index];
              final highlighted = index == player.currentIndex;
              return _QueueTile(
                key: ValueKey('player-queue-$index'),
                index: index,
                item: item,
                highlighted: highlighted,
                playing: highlighted && player.audio.playing,
                scheme: scheme,
                onTap: () => controller.jumpTo(index),
                onRemove: () => controller.removeFromQueue(index),
              );
            },
          );

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            OmniSpace.sm,
            OmniSpace.xs,
            OmniSpace.xxs,
            OmniSpace.xs,
          ),
          child: Row(
            children: [
              Icon(Icons.queue_music_rounded, size: 18, color: scheme.primary),
              const SizedBox(width: OmniSpace.xs),
              Expanded(
                child: Text(
                  context.trArgs('Очередь · {0}', [queue.length]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: Colors.white,
                  ),
                ),
              ),
              if (player.currentIndex >= 0 && queue.length > 3)
                IconButton(
                  key: const ValueKey('player-queue-current'),
                  tooltip: context.tr('К текущему треку'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 19,
                  color: Colors.white.withValues(alpha: 0.70),
                  onPressed: () => _scrollToCurrent(player.currentIndex),
                  icon: const Icon(Icons.my_location_rounded),
                ),
              IconButton(
                key: const ValueKey('player-queue-shuffle'),
                tooltip: context.tr('Перемешать очередь'),
                visualDensity: VisualDensity.compact,
                iconSize: 19,
                color: Colors.white.withValues(alpha: 0.70),
                onPressed: queue.length > 1 ? controller.shuffleQueue : null,
                icon: const Icon(Icons.shuffle_rounded),
              ),
              TextButton.icon(
                key: const ValueKey('player-queue-clear'),
                style: TextButton.styleFrom(
                  foregroundColor: Colors.white.withValues(alpha: 0.70),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: OmniSpace.sm),
                ),
                onPressed: queue.isEmpty ? null : controller.stop,
                icon: const Icon(Icons.clear_all_rounded, size: 18),
                label: Text(context.tr('Очистить')),
              ),
            ],
          ),
        ),
        Expanded(child: list),
        if (widget.height != null && queue.length > 4)
          Padding(
            padding: const EdgeInsets.only(top: OmniSpace.xxs),
            child: Center(
              child: TextButton.icon(
                key: const ValueKey('player-queue-show-all'),
                style: TextButton.styleFrom(
                  foregroundColor: Colors.white.withValues(alpha: 0.78),
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: _openFullQueue,
                icon: const Icon(Icons.expand_more_rounded, size: 18),
                label: Text(context.tr('Показать все')),
              ),
            ),
          ),
      ],
    );

    if (widget.height != null) {
      return SizedBox(
        height: widget.height,
        child: _QueueCard(child: content),
      );
    }
    return _QueueCard(child: content);
  }
}

class _QueueCard extends StatelessWidget {
  const _QueueCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(OmniSpace.sm),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.22),
        borderRadius: BorderRadius.circular(OmniRadii.xl),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: child,
    );
  }
}

class _QueueTile extends StatelessWidget {
  const _QueueTile({
    super.key,
    required this.index,
    required this.item,
    required this.highlighted,
    required this.playing,
    required this.scheme,
    required this.onTap,
    required this.onRemove,
  });

  final int index;
  final PlayerQueueItem item;
  final bool highlighted;
  final bool playing;
  final ColorScheme scheme;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Material(
        color: highlighted
            ? scheme.primary.withValues(alpha: 0.16)
            : Colors.white.withValues(alpha: 0.04),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniRadii.lg),
          side: BorderSide(
            color: highlighted
                ? scheme.primary.withValues(alpha: 0.42)
                : Colors.white.withValues(alpha: 0.05),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Row(
            children: [
              ReorderableDragStartListener(
                index: index,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    OmniSpace.xs,
                    OmniSpace.sm,
                    OmniSpace.xxs,
                    OmniSpace.sm,
                  ),
                  child: Icon(
                    Icons.drag_indicator_rounded,
                    size: 18,
                    color: Colors.white.withValues(alpha: 0.38),
                  ),
                ),
              ),
              OmniArtwork(
                url: item.coverUrl,
                size: 44,
                radius: 12,
                fallbackIcon: Icons.music_note_rounded,
              ),
              const SizedBox(width: OmniSpace.sm),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (highlighted)
                          Padding(
                            padding: const EdgeInsets.only(right: 5),
                            child: Icon(
                              playing
                                  ? Icons.graphic_eq_rounded
                                  : Icons.play_arrow_rounded,
                              size: 15,
                              color: scheme.primary,
                            ),
                          ),
                        Expanded(
                          child: Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: highlighted
                                  ? FontWeight.w700
                                  : FontWeight.w600,
                              color: highlighted
                                  ? Colors.white
                                  : Colors.white.withValues(alpha: 0.90),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 1),
                    Text(
                      item.artists.isEmpty
                          ? context.tr('Неизвестный исполнитель')
                          : item.artists.join(', '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.white.withValues(alpha: 0.58),
                      ),
                    ),
                  ],
                ),
              ),
              if (item.duration != null)
                Padding(
                  padding: const EdgeInsets.only(left: OmniSpace.xs),
                  child: Text(
                    formatDuration(item.duration!),
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.white.withValues(alpha: 0.54),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              IconButton(
                key: ValueKey('player-queue-remove-$index'),
                tooltip: context.tr('Убрать из очереди'),
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                color: Colors.white.withValues(alpha: 0.55),
                onPressed: onRemove,
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
