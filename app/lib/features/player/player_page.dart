import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform_services.dart';
import '../../core/providers.dart';
import '../../widgets/ambient_background.dart';
import '../../widgets/media_tile.dart';
import '../../widgets/omni_artwork.dart';
import '../playlists/playlist_actions.dart';
import '../trackers/tracker_controller.dart';
import 'audio_visualizer.dart';
import 'lyrics_panel.dart';
import 'player_controller.dart';

class PlayerPage extends ConsumerStatefulWidget {
  const PlayerPage({super.key});

  @override
  ConsumerState<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends ConsumerState<PlayerPage> {
  int _tab = 0;

  void _openSearch() {
    ref.read(tabIndexProvider.notifier).select(1);
    final navigator = Navigator.maybeOf(context);
    if (navigator != null && navigator.canPop()) navigator.pop();
  }

  void _selectTab(int next) {
    if (_tab == next) return;
    setState(() => _tab = next);
    if (next == 1 && !ref.read(playerControllerProvider).lyricsVisible) {
      unawaited(ref.read(playerControllerProvider.notifier).toggleLyrics());
    }
  }

  void _toggleLyricsFromAppBar() {
    final controller = ref.read(playerControllerProvider.notifier);
    final willShow = !ref.read(playerControllerProvider).lyricsVisible;
    unawaited(controller.toggleLyrics());
    if (willShow && _tab != 1) {
      setState(() => _tab = 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final player = ref.watch(playerControllerProvider);
    final item = player.current;
    final scheme = Theme.of(context).colorScheme;

    ref.listen<PlayerState>(playerControllerProvider, (previous, next) {
      if (next.lyricsVisible &&
          !(previous?.lyricsVisible ?? false) &&
          _tab != 1) {
        setState(() => _tab = 1);
      }
    });

    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: AmbientArtworkBackground(
            artworkUrl: item?.coverUrl,
            blurSigma: 72,
            opacity: 0.85,
          ),
        ),
        Scaffold(
          backgroundColor: Colors.transparent,
          extendBodyBehindAppBar: true,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            scrolledUnderElevation: 0,
            elevation: 0,
            foregroundColor: Colors.white,
            title: const Text(
              'Сейчас играет',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
            actions: [
              IconButton(
                key: const ValueKey('player-add-playlist'),
                tooltip: 'Добавить в плейлист',
                onPressed: item == null
                    ? null
                    : () => showAddToPlaylistDialog(context, ref, item),
                icon: const Icon(Icons.playlist_add_rounded),
              ),
              IconButton(
                key: const ValueKey('player-love'),
                tooltip: 'Любить в Last.fm',
                onPressed: item == null
                    ? null
                    : () async {
                        final tracker = ref.read(
                          trackerControllerProvider.notifier,
                        );
                        await tracker.love(item.artists.join(', '), item.title);
                        if (!context.mounted) return;
                        final state = ref.read(trackerControllerProvider);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              state.info ?? state.error ?? 'Last.fm',
                            ),
                          ),
                        );
                      },
                icon: const Icon(Icons.favorite_border_rounded),
              ),
              IconButton(
                key: const ValueKey('player-lyrics-toggle'),
                tooltip: 'Текст песни',
                onPressed: item == null ? null : _toggleLyricsFromAppBar,
                icon: Icon(
                  player.lyricsVisible
                      ? Icons.lyrics_rounded
                      : Icons.lyrics_outlined,
                ),
              ),
              if (Platform.isWindows)
                IconButton(
                  key: const ValueKey('player-hud'),
                  tooltip: 'Mini-HUD (Ctrl+H)',
                  onPressed: () async {
                    await ref
                        .read(platformServicesProvider)
                        .setDesktopHud(enabled: true);
                    if (context.mounted) unawaited(context.push('/hud'));
                  },
                  icon: const Icon(Icons.picture_in_picture_alt_rounded),
                ),
            ],
          ),
          body: SafeArea(
            bottom: false,
            child: item == null
                ? _buildEmptyState(context, scheme)
                : _buildContent(context, player, item, scheme),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyState(BuildContext context, ColorScheme scheme) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Container(
            padding: const EdgeInsets.all(28),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.42),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 96,
                  height: 96,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        scheme.primary.withValues(alpha: 0.85),
                        scheme.secondary.withValues(alpha: 0.55),
                      ],
                    ),
                  ),
                  child: const Icon(
                    Icons.graphic_eq_rounded,
                    size: 44,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 20),
                const Text(
                  'Ничего не играет',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Выберите трек в медиатеке, найдите песню или включите радиостанцию — плеер продолжит с того места, где вы остановились.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.70),
                    fontSize: 13.5,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  key: const ValueKey('player-empty-search'),
                  onPressed: _openSearch,
                  icon: const Icon(Icons.search_rounded),
                  label: const Text('Открыть поиск'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    PlayerState player,
    PlayerQueueItem item,
    ColorScheme scheme,
  ) {
    final errorText = player.error ?? player.audio.error;
    final hasError = errorText != null && errorText.trim().isNotEmpty;

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 920;
        final topPad = MediaQuery.paddingOf(context).top + kToolbarHeight;

        if (wide) {
          final coverSize = math
              .min(
                math.min(
                  constraints.maxWidth * 0.42,
                  constraints.maxHeight * 0.55,
                ),
                420.0,
              )
              .clamp(180.0, 420.0);
          return Padding(
            padding: EdgeInsets.only(top: topPad),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1180),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      flex: 5,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(28, 12, 16, 24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _CoverArt(
                              coverUrl: item.coverUrl,
                              size: coverSize,
                              radius: 30,
                            ),
                            const SizedBox(height: 24),
                            const AudioVisualizer(),
                          ],
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 5,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(16, 12, 28, 24),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 520),
                            child: _buildInfoAndControls(
                              context,
                              player,
                              item,
                              scheme,
                              hasError: hasError,
                              errorText: errorText,
                              centered: false,
                              includeVisualizer: false,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        final width = constraints.maxWidth;
        final coverSize = math.min(width - 64, 340.0).clamp(160.0, 340.0);
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(20, topPad + 8, 20, 32),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: _CoverArt(
                      coverUrl: item.coverUrl,
                      size: coverSize,
                      radius: 28,
                    ),
                  ),
                  const SizedBox(height: 18),
                  _buildInfoAndControls(
                    context,
                    player,
                    item,
                    scheme,
                    hasError: hasError,
                    errorText: errorText,
                    centered: true,
                    includeVisualizer: true,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildInfoAndControls(
    BuildContext context,
    PlayerState player,
    PlayerQueueItem item,
    ColorScheme scheme, {
    required bool hasError,
    required String? errorText,
    required bool centered,
    required bool includeVisualizer,
  }) {
    final controller = ref.read(playerControllerProvider.notifier);
    final lossless = _isLosslessCodec(item.codecLabel);
    final alignment = centered
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start;
    final textAlign = centered ? TextAlign.center : TextAlign.start;

    return Column(
      crossAxisAlignment: alignment,
      children: [
        Text(
          item.title,
          textAlign: textAlign,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.4,
            height: 1.12,
            color: Colors.white,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          item.artists.isEmpty
              ? 'Неизвестный исполнитель'
              : item.artists.join(', '),
          textAlign: textAlign,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 16,
            color: Colors.white.withValues(alpha: 0.80),
          ),
        ),
        if (item.album != null && item.album!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              item.album!,
              textAlign: textAlign,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                color: Colors.white.withValues(alpha: 0.50),
              ),
            ),
          ),
        const SizedBox(height: 12),
        Wrap(
          alignment: centered ? WrapAlignment.center : WrapAlignment.start,
          spacing: 8,
          runSpacing: 6,
          children: [
            if (item.sourceBadge != null) _InfoChip(item.sourceBadge!),
            if (item.codecLabel != null) _InfoChip(item.codecLabel!),
            if (item.bitrateKbps != null && item.bitrateKbps! > 0)
              _InfoChip('${item.bitrateKbps} kbps'),
            if (lossless) const _InfoChip('Lossless', highlighted: true),
            if (player.resolvedSourceId == 'preview')
              const _InfoChip(
                'Превью 30 с',
                key: ValueKey('player-preview-badge'),
                highlighted: true,
              ),
            if (item.bitrateKbps != null &&
                item.bitrateKbps! > 0 &&
                item.bitrateKbps! < 96)
              const _InfoChip('Низкий битрейт'),
            if (item.cue != null) _InfoChip('CUE ${item.cue!.trackNumber}'),
          ],
        ),
        if (hasError) ...[
          const SizedBox(height: 12),
          Container(
            key: const ValueKey('player-error'),
            padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.40),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: Colors.redAccent.withValues(alpha: 0.45),
              ),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  color: Colors.redAccent,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    errorText!,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.35,
                      color: Colors.white.withValues(alpha: 0.86),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                OutlinedButton(
                  key: const ValueKey('player-retry'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.28),
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: controller.retryCurrent,
                  child: const Text('Повторить'),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 14),
        Align(
          alignment: centered ? Alignment.center : Alignment.centerLeft,
          child: SegmentedButton<int>(
            key: const ValueKey('player-tabs'),
            showSelectedIcon: false,
            selected: {_tab},
            onSelectionChanged: (selection) => _selectTab(selection.first),
            segments: const [
              ButtonSegment(
                value: 0,
                icon: Icon(Icons.play_circle_outline_rounded, size: 18),
                label: Text('Плеер'),
              ),
              ButtonSegment(
                value: 1,
                icon: Icon(Icons.lyrics_outlined, size: 18),
                label: Text('Текст'),
              ),
              ButtonSegment(
                value: 2,
                icon: Icon(Icons.queue_music_rounded, size: 18),
                label: Text('Очередь'),
              ),
            ],
          ),
        ),
        if (_tab == 1) ...[
          const SizedBox(height: 14),
          _buildLyricsTab(context, player, scheme),
        ] else if (_tab == 2) ...[
          const SizedBox(height: 14),
          _buildQueueTab(context, player, scheme),
        ],
        const SizedBox(height: 14),
        _buildProgress(context, player, scheme),
        const SizedBox(height: 6),
        _buildTransport(player, scheme),
        const SizedBox(height: 6),
        _buildVolume(player, scheme),
        if (includeVisualizer) ...[
          const AudioVisualizer(),
          const SizedBox(height: 4),
        ],
        const SizedBox(height: 6),
        _SleepTimerChips(player: player, controller: controller),
      ],
    );
  }

  Widget _buildProgress(
    BuildContext context,
    PlayerState player,
    ColorScheme scheme,
  ) {
    final controller = ref.read(playerControllerProvider.notifier);
    final audio = player.audio;
    final durationMs = audio.duration.inMilliseconds;
    final maxMs = durationMs > 0 ? durationMs : 1;
    final valueMs = audio.position.inMilliseconds.clamp(0, maxMs);
    final timeStyle = TextStyle(
      color: Colors.white.withValues(alpha: 0.60),
      fontSize: 12,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SliderTheme(
          data: _sliderTheme(context, scheme),
          child: Slider(
            key: const ValueKey('player-progress'),
            min: 0,
            max: maxMs.toDouble(),
            value: valueMs.toDouble(),
            onChanged: (value) =>
                controller.seek(Duration(milliseconds: value.round())),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(formatDuration(audio.position), style: timeStyle),
              Text(formatDuration(audio.duration), style: timeStyle),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTransport(PlayerState player, ColorScheme scheme) {
    final controller = ref.read(playerControllerProvider.notifier);
    final audio = player.audio;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          tooltip: '−15 секунд',
          iconSize: 26,
          color: Colors.white.withValues(alpha: 0.70),
          onPressed: () => controller.seekBy(const Duration(seconds: -15)),
          icon: const Icon(Icons.replay_10_rounded),
        ),
        IconButton(
          key: const ValueKey('player-prev'),
          tooltip: 'Предыдущий',
          iconSize: 32,
          color: Colors.white,
          onPressed: controller.previous,
          icon: const Icon(Icons.skip_previous_rounded),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 68,
          height: 68,
          child: FilledButton(
            key: const ValueKey('player-play-pause'),
            style: FilledButton.styleFrom(
              shape: const CircleBorder(),
              padding: EdgeInsets.zero,
            ),
            onPressed: player.loading ? null : controller.togglePlayPause,
            child: player.loading || audio.buffering
                ? SizedBox(
                    width: 26,
                    height: 26,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: scheme.onPrimary,
                    ),
                  )
                : Icon(
                    audio.playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: 36,
                  ),
          ),
        ),
        const SizedBox(width: 8),
        IconButton(
          key: const ValueKey('player-next'),
          tooltip: 'Следующий',
          iconSize: 32,
          color: Colors.white,
          onPressed: controller.next,
          icon: const Icon(Icons.skip_next_rounded),
        ),
        IconButton(
          tooltip: '+30 секунд',
          iconSize: 26,
          color: Colors.white.withValues(alpha: 0.70),
          onPressed: () => controller.seekBy(const Duration(seconds: 30)),
          icon: const Icon(Icons.forward_30_rounded),
        ),
      ],
    );
  }

  Widget _buildVolume(PlayerState player, ColorScheme scheme) {
    final controller = ref.read(playerControllerProvider.notifier);
    return Row(
      children: [
        Icon(
          Icons.volume_up_rounded,
          size: 20,
          color: Colors.white.withValues(alpha: 0.70),
        ),
        Expanded(
          child: SliderTheme(
            data: _sliderTheme(context, scheme),
            child: Slider(
              min: 0,
              max: 1,
              value: player.volume.clamp(0.0, 1.0),
              onChanged: controller.setVolume,
            ),
          ),
        ),
      ],
    );
  }

  SliderThemeData _sliderTheme(BuildContext context, ColorScheme scheme) {
    return SliderTheme.of(context).copyWith(
      activeTrackColor: scheme.primary,
      inactiveTrackColor: Colors.white.withValues(alpha: 0.18),
      thumbColor: Colors.white,
      overlayColor: scheme.primary.withValues(alpha: 0.20),
      trackHeight: 4,
    );
  }

  Widget _buildLyricsTab(
    BuildContext context,
    PlayerState player,
    ColorScheme scheme,
  ) {
    final controller = ref.read(playerControllerProvider.notifier);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!player.lyricsVisible)
            _LyricsPrompt(
              player: player,
              scheme: scheme,
              onFetch: controller.fetchLyrics,
              onShow: controller.toggleLyrics,
            )
          else ...[
            const PlayerLyricsPanel(),
            if (player.lyrics == null && !player.lyricsLoading)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Center(
                  child: FilledButton.tonalIcon(
                    key: const ValueKey('player-lyrics-fetch'),
                    onPressed: controller.fetchLyrics,
                    icon: const Icon(Icons.search_rounded, size: 18),
                    label: const Text('Найти текст'),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildQueueTab(
    BuildContext context,
    PlayerState player,
    ColorScheme scheme,
  ) {
    final controller = ref.read(playerControllerProvider.notifier);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Очередь · ${player.queue.length}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: Colors.white,
                  ),
                ),
              ),
              if (player.queue.isNotEmpty)
                TextButton.icon(
                  key: const ValueKey('player-queue-clear'),
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.white.withValues(alpha: 0.70),
                  ),
                  onPressed: controller.stop,
                  icon: const Icon(Icons.clear_all_rounded, size: 18),
                  label: const Text('Очистить'),
                ),
            ],
          ),
          if (player.queue.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: Text(
                  'Очередь пуста',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.60),
                    fontSize: 13,
                  ),
                ),
              ),
            )
          else
            for (var i = 0; i < player.queue.length; i++)
              _QueueRow(
                key: ValueKey('player-queue-$i'),
                item: player.queue[i],
                highlighted: i == player.currentIndex,
                scheme: scheme,
                onTap: () => controller.jumpTo(i),
              ),
        ],
      ),
    );
  }
}

class _CoverArt extends StatelessWidget {
  const _CoverArt({
    required this.coverUrl,
    required this.size,
    required this.radius,
  });

  final String? coverUrl;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.55),
            blurRadius: 40,
            offset: const Offset(0, 18),
          ),
        ],
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: OmniArtwork(
        url: coverUrl,
        size: size,
        radius: radius,
        fallbackIcon: Icons.album_rounded,
        heroTag: 'now-playing-art',
      ),
    );
  }
}

class _QueueRow extends StatelessWidget {
  const _QueueRow({
    super.key,
    required this.item,
    required this.highlighted,
    required this.scheme,
    required this.onTap,
  });

  final PlayerQueueItem item;
  final bool highlighted;
  final ColorScheme scheme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Material(
        color: highlighted
            ? scheme.primary.withValues(alpha: 0.14)
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: highlighted
                ? scheme.primary.withValues(alpha: 0.35)
                : Colors.white.withValues(alpha: 0.05),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                OmniArtwork(
                  url: item.coverUrl,
                  size: 44,
                  radius: 10,
                  fallbackIcon: Icons.music_note_rounded,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: highlighted
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.90),
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        item.artists.isEmpty
                            ? 'Неизвестный исполнитель'
                            : item.artists.join(', '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.white.withValues(alpha: 0.60),
                        ),
                      ),
                    ],
                  ),
                ),
                if (item.duration != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    formatDuration(item.duration!),
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.white.withValues(alpha: 0.54),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LyricsPrompt extends StatelessWidget {
  const _LyricsPrompt({
    required this.player,
    required this.scheme,
    required this.onFetch,
    required this.onShow,
  });

  final PlayerState player;
  final ColorScheme scheme;
  final Future<void> Function({String? translateTo}) onFetch;
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: Column(
        children: [
          if (player.lyricsLoading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            Icon(
              Icons.lyrics_outlined,
              size: 30,
              color: Colors.white.withValues(alpha: 0.55),
            ),
          const SizedBox(height: 8),
          Text(
            player.lyricsError ??
                (player.lyricsLoading
                    ? 'Ищем текст…'
                    : player.lyrics != null
                    ? 'Текст загружен'
                    : 'Текст песни ещё не загружен'),
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.68),
              fontSize: 12.5,
            ),
          ),
          const SizedBox(height: 12),
          if (!player.lyricsLoading)
            player.lyrics != null
                ? FilledButton.tonalIcon(
                    key: const ValueKey('player-lyrics-show'),
                    onPressed: onShow,
                    icon: const Icon(Icons.lyrics_rounded, size: 18),
                    label: const Text('Показать текст'),
                  )
                : FilledButton.tonalIcon(
                    key: const ValueKey('player-lyrics-fetch'),
                    onPressed: onFetch,
                    icon: const Icon(Icons.search_rounded, size: 18),
                    label: const Text('Найти текст'),
                  ),
        ],
      ),
    );
  }
}

class _SleepTimerChips extends StatelessWidget {
  const _SleepTimerChips({required this.player, required this.controller});

  final PlayerState player;
  final PlayerController controller;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.bedtime_outlined,
                size: 16,
                color: Colors.white.withValues(alpha: 0.62),
              ),
              const SizedBox(width: 6),
              Text(
                'Таймер сна',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.white.withValues(alpha: 0.62),
                ),
              ),
            ],
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          alignment: WrapAlignment.center,
          children: [
            ActionChip(
              key: const ValueKey('player-sleep-15'),
              avatar: Icon(
                Icons.bedtime_rounded,
                size: 16,
                color: scheme.primary,
              ),
              label: const Text('Сон 15 мин'),
              onPressed: () =>
                  controller.setSleepTimer(const Duration(minutes: 15)),
            ),
            ActionChip(
              key: const ValueKey('player-sleep-30'),
              label: const Text('30 мин'),
              onPressed: () =>
                  controller.setSleepTimer(const Duration(minutes: 30)),
            ),
            ActionChip(
              key: const ValueKey('player-sleep-track'),
              label: const Text('После трека'),
              onPressed: () => controller.setSleepTimer(
                Duration.zero,
                afterCurrentTrack: true,
              ),
            ),
            if (player.hasSleepTimer)
              ActionChip(
                key: const ValueKey('player-sleep-cancel'),
                avatar: const Icon(Icons.close_rounded, size: 16),
                label: Text(
                  player.sleepEndsAtMs != null
                      ? 'Осталось ${formatDuration(Duration(milliseconds: (player.sleepEndsAtMs! - DateTime.now().millisecondsSinceEpoch).clamp(0, 1 << 40)))}'
                      : 'После трека',
                ),
                onPressed: controller.cancelSleepTimer,
              ),
            if (player.sleepEndsAtMs != null)
              ActionChip(
                key: const ValueKey('player-sleep-extend'),
                avatar: const Icon(Icons.more_time_rounded, size: 16),
                label: Text(
                  player.sleepExtends > 0
                      ? '+5 мин (${player.sleepExtends})'
                      : '+5 мин',
                ),
                onPressed: () =>
                    controller.extendSleepTimer(const Duration(minutes: 5)),
              ),
          ],
        ),
      ],
    );
  }
}

class _InfoChip extends StatelessWidget {
  const _InfoChip(this.label, {super.key, this.highlighted = false});

  final String label;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: highlighted
            ? scheme.secondary.withValues(alpha: 0.24)
            : Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(
          color: highlighted
              ? scheme.secondary.withValues(alpha: 0.50)
              : Colors.white.withValues(alpha: 0.10),
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: highlighted
              ? Colors.white
              : Colors.white.withValues(alpha: 0.72),
        ),
      ),
    );
  }
}

bool _isLosslessCodec(String? codecLabel) {
  final label = codecLabel?.trim().toUpperCase() ?? '';
  return label == 'FLAC' ||
      label == 'ALAC' ||
      label == 'WAV' ||
      label == 'AIFF' ||
      label == 'DSD';
}
