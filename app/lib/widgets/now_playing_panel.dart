import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../core/artwork_palette.dart';
import '../core/l10n.dart';
import '../core/omni_tokens.dart';
import '../core/source_labels.dart';
import '../features/player/player_controller.dart';
import '../features/playlists/playlist_actions.dart';
import 'omni_artwork.dart';

/// Persistent right-hand "Now Playing" panel for wide desktop layouts.
///
/// Shows the current track with artwork, transport controls, progress, quick actions
/// (lyrics, Last.fm love, add to playlist) and the upcoming queue. Keeps a calm,
/// editorial empty state when nothing is playing yet.
class NowPlayingPanel extends ConsumerWidget {
  const NowPlayingPanel({super.key, this.width = 336});

  final double width;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = ref.watch(playerControllerProvider);
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final base = isDark ? const Color(0xFF05070C) : scheme.surfaceContainerLow;
    final item = player.current;
    final hasCover = item?.coverUrl?.trim().isNotEmpty ?? false;
    final palette = ref.watch(artworkPaletteProvider);
    final seed = (hasCover ? palette : null) ?? scheme.primary;
    final aurora = OmniPalette.aurora(seed);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return AnimatedContainer(
      key: const ValueKey('now-playing-panel'),
      width: width,
      duration: reduceMotion ? Duration.zero : OmniMotion.slow,
      curve: OmniMotion.standard,
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: scheme.outlineVariant, width: 1),
        ),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0.0, 0.45, 1.0],
          colors: [
            Color.alphaBlend(aurora[0].withValues(alpha: 0.22), base),
            Color.alphaBlend(aurora[1].withValues(alpha: 0.08), base),
            base,
          ],
        ),
      ),
      child: item == null
          ? _EmptyState(scheme: scheme)
          : _PanelContent(
              width: width,
              player: player,
              item: item,
              scheme: scheme,
              isDark: isDark,
              seed: seed,
            ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.scheme});

  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: OmniRadii.xxl + 4,
          vertical: OmniSpace.xxxl,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 104,
              height: 104,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    scheme.primary.withValues(alpha: 0.28),
                    scheme.secondary.withValues(alpha: 0.10),
                  ],
                ),
                border: Border.all(color: scheme.outlineVariant),
                boxShadow: [
                  BoxShadow(
                    color: scheme.primary.withValues(alpha: 0.18),
                    blurRadius: 28,
                    spreadRadius: -6,
                  ),
                ],
              ),
              alignment: Alignment.center,
              child: Icon(
                Icons.graphic_eq_rounded,
                size: 42,
                color: scheme.primary.withValues(alpha: 0.9),
              ),
            ),
            const SizedBox(height: OmniSpace.xl),
            Text(
              context.tr('Ничего не играет'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.1,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: OmniSpace.xs),
            Text(
              context.tr('Выберите трек, включите волну или радио'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                height: 1.35,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PanelContent extends ConsumerWidget {
  const _PanelContent({
    required this.width,
    required this.player,
    required this.item,
    required this.scheme,
    required this.isDark,
    required this.seed,
  });

  final double width;
  final PlayerState player;
  final PlayerQueueItem item;
  final ColorScheme scheme;
  final bool isDark;
  final Color seed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(playerControllerProvider.notifier);
    final audio = player.audio;
    final aurora = OmniPalette.aurora(seed);
    final accent = aurora[0];
    final accentEnd = aurora[1];
    final favorite = player.currentFavorite;
    final canFavorite = item.track != null || item.kind == PlaybackKind.local;
    final favoriteColor = Color.lerp(accent, const Color(0xFFFF4D8D), 0.45)!;
    final rawError = player.error ?? audio.error;
    final errorText = rawError != null && rawError.trim().isNotEmpty
        ? rawError
        : null;
    final durationMs = audio.duration.inMilliseconds;
    final maxMs = durationMs > 0 ? durationMs : 1;
    final valueMs = audio.position.inMilliseconds.clamp(0, maxMs);
    final timeStyle = TextStyle(
      color: scheme.onSurfaceVariant,
      fontSize: 11,
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final artworkSize = (width - OmniSpace.huge).clamp(120.0, 420.0);
    final compactSliderTheme = SliderTheme.of(context).copyWith(
      trackHeight: 3,
      activeTrackColor: accent,
      thumbColor: accent,
      overlayColor: accent.withValues(alpha: 0.16),
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
    );

    final upcoming = <({int index, PlayerQueueItem item})>[];
    for (
      var i = player.currentIndex + 1;
      i < player.queue.length && upcoming.length < 4;
      i++
    ) {
      upcoming.add((index: i, item: player.queue[i]));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            OmniSpace.lg,
            OmniSpace.md,
            OmniSpace.sm,
            2,
          ),
          child: Row(
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: scheme.primary,
                  boxShadow: [
                    BoxShadow(
                      color: scheme.primary.withValues(alpha: 0.6),
                      blurRadius: 8,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: OmniSpace.sm),
              Expanded(
                child: Text(
                  context.tr('СЕЙЧАС ИГРАЕТ'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.2,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('now-panel-open'),
                tooltip: context.tr('Открыть плеер'),
                visualDensity: VisualDensity.compact,
                onPressed: () => context.push('/player'),
                icon: const Icon(Icons.open_in_full_rounded, size: 18),
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              OmniSpace.lg,
              OmniSpace.xs,
              OmniSpace.lg,
              OmniSpace.xl,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(OmniRadii.xxl),
                      boxShadow: [
                        BoxShadow(
                          color: accent.withValues(alpha: isDark ? 0.34 : 0.22),
                          blurRadius: 44,
                          spreadRadius: -6,
                          offset: const Offset(0, 16),
                        ),
                        BoxShadow(
                          color: accentEnd.withValues(
                            alpha: isDark ? 0.18 : 0.10,
                          ),
                          blurRadius: 30,
                          spreadRadius: -10,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: OmniArtwork(
                      url: item.coverUrl,
                      size: artworkSize,
                      radius: OmniRadii.xxl,
                      fallbackIcon: Icons.album_rounded,
                    ),
                  ),
                ),
                const SizedBox(height: OmniSpace.lg),
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                    height: 1.2,
                    color: scheme.onSurface,
                  ),
                ),
                if (item.artists.isNotEmpty) ...[
                  const SizedBox(height: OmniSpace.xxs),
                  Text(
                    item.artists.join(', '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if ((item.sourceBadge != null &&
                        item.sourceBadge!.trim().isNotEmpty) ||
                    player.resolvedSourceId == 'preview') ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: OmniSpace.xs,
                    runSpacing: OmniSpace.xs,
                    children: [
                      if (item.sourceBadge != null &&
                          item.sourceBadge!.trim().isNotEmpty)
                        _SourceBadge(
                          label: localizedSourceBadge(
                            item.sourceBadge!,
                            tr: context.tr,
                            trArgs: context.trArgs,
                          ),
                        ),
                      if (player.resolvedSourceId == 'preview')
                        _SourceBadge(
                          label: context.tr('Превью 30 с'),
                          highlighted: true,
                        ),
                    ],
                  ),
                ],
                if (errorText != null) ...[
                  const SizedBox(height: OmniSpace.md),
                  _ErrorCard(
                    message: errorText,
                    onRetry: controller.retryCurrent,
                  ),
                ],
                const SizedBox(height: OmniSpace.sm),
                SizedBox(
                  height: 28,
                  child: SliderTheme(
                    data: compactSliderTheme,
                    child: Slider(
                      key: const ValueKey('now-panel-progress'),
                      min: 0,
                      max: maxMs.toDouble(),
                      value: valueMs.toDouble(),
                      onChanged: durationMs > 0
                          ? (value) => controller.seek(
                              Duration(milliseconds: value.round()),
                            )
                          : null,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: OmniSpace.xxs,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(_formatDuration(audio.position), style: timeStyle),
                      Text(_formatDuration(audio.duration), style: timeStyle),
                    ],
                  ),
                ),
                const SizedBox(height: OmniSpace.md),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      key: const ValueKey('now-panel-prev'),
                      tooltip: context.tr('Предыдущий'),
                      iconSize: 28,
                      onPressed: controller.previous,
                      icon: const Icon(Icons.skip_previous_rounded),
                    ),
                    const SizedBox(width: OmniSpace.md),
                    Container(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [accent, accentEnd],
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: accent.withValues(alpha: 0.46),
                            blurRadius: 24,
                            spreadRadius: -4,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: SizedBox(
                        width: 54,
                        height: 54,
                        child: Material(
                          color: Colors.transparent,
                          shape: const CircleBorder(),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            key: const ValueKey('now-panel-play'),
                            customBorder: const CircleBorder(),
                            onTap: player.loading
                                ? null
                                : controller.togglePlayPause,
                            child: Center(
                              child: player.loading || audio.buffering
                                  ? SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2.4,
                                        color: accent.computeLuminance() > 0.55
                                            ? const Color(0xFF0A0C12)
                                            : Colors.white,
                                      ),
                                    )
                                  : Icon(
                                      audio.playing
                                          ? Icons.pause_rounded
                                          : Icons.play_arrow_rounded,
                                      size: 28,
                                      color: accent.computeLuminance() > 0.55
                                          ? const Color(0xFF0A0C12)
                                          : Colors.white,
                                    ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: OmniSpace.md),
                    IconButton(
                      key: const ValueKey('now-panel-next'),
                      tooltip: context.tr('Следующий'),
                      iconSize: 28,
                      onPressed: controller.next,
                      icon: const Icon(Icons.skip_next_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: OmniSpace.xs),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: OmniSpace.xs,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.onSurface.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(OmniRadii.pill),
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        key: const ValueKey('now-panel-lyrics'),
                        tooltip: context.tr('Текст'),
                        visualDensity: VisualDensity.compact,
                        onPressed: controller.toggleLyrics,
                        icon: Icon(
                          player.lyricsVisible
                              ? Icons.lyrics_rounded
                              : Icons.lyrics_outlined,
                          color: player.lyricsVisible ? scheme.primary : null,
                        ),
                      ),
                      const SizedBox(width: OmniSpace.xs),
                      IconButton(
                        key: const ValueKey('now-panel-love'),
                        tooltip: favorite
                            ? context.tr('Убрать из избранного')
                            : context.tr('В избранное'),
                        visualDensity: VisualDensity.compact,
                        onPressed: canFavorite
                            ? controller.toggleFavorite
                            : null,
                        icon: Icon(
                          favorite
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                          color: favorite ? favoriteColor : null,
                        ),
                      ),
                      const SizedBox(width: OmniSpace.xs),
                      IconButton(
                        key: const ValueKey('now-panel-playlist'),
                        tooltip: context.tr('Добавить в плейлист'),
                        visualDensity: VisualDensity.compact,
                        onPressed: () =>
                            showAddToPlaylistDialog(context, ref, item),
                        icon: const Icon(Icons.playlist_add_rounded),
                      ),
                    ],
                  ),
                ),
                if (upcoming.isNotEmpty) ...[
                  const SizedBox(height: OmniSpace.lg),
                  Text(
                    context.tr('Далее'),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.2,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: OmniSpace.xs),
                  for (final entry in upcoming)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          key: ValueKey('now-panel-queue-${entry.index}'),
                          borderRadius: BorderRadius.circular(OmniRadii.md),
                          onTap: () => controller.jumpTo(entry.index),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: OmniSpace.xxs,
                              vertical: 5,
                            ),
                            child: Row(
                              children: [
                                OmniArtwork(
                                  url: entry.item.coverUrl,
                                  size: 40,
                                  radius: OmniRadii.sm + 2,
                                  fallbackIcon: Icons.music_note_rounded,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        entry.item.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                          color: scheme.onSurface,
                                        ),
                                      ),
                                      const SizedBox(height: 1),
                                      Text(
                                        entry.item.artists.join(', '),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _SourceBadge extends StatelessWidget {
  const _SourceBadge({required this.label, this.highlighted = false});

  final String label;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: OmniSpace.sm,
        vertical: 3,
      ),
      decoration: BoxDecoration(
        color: highlighted
            ? scheme.primary.withValues(alpha: 0.18)
            : scheme.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(OmniRadii.sm),
        border: Border.all(
          color: highlighted
              ? scheme.primary.withValues(alpha: 0.4)
              : scheme.outlineVariant,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.1,
          color: highlighted ? scheme.primary : scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('now-panel-error'),
      padding: const EdgeInsets.fromLTRB(
        OmniSpace.md,
        OmniSpace.sm,
        OmniSpace.xs,
        OmniSpace.sm,
      ),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.error.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: scheme.error, size: 18),
          const SizedBox(width: OmniSpace.sm),
          Expanded(
            child: Text(
              context.tr(message),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.3,
                color: scheme.onErrorContainer,
              ),
            ),
          ),
          const SizedBox(width: OmniSpace.xxs),
          TextButton(
            key: const ValueKey('now-panel-retry'),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: onRetry,
            child: Text(context.tr('Повторить')),
          ),
        ],
      ),
    );
  }
}

String _formatDuration(Duration duration) {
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
