import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_settings.dart';
import '../../core/platform_services.dart';
import '../../widgets/media_tile.dart';
import '../playlists/playlist_actions.dart';
import '../trackers/tracker_controller.dart';
import 'audio_visualizer.dart';
import 'lyrics_panel.dart';
import 'player_controller.dart';

class PlayerPage extends ConsumerWidget {
  const PlayerPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = ref.watch(playerControllerProvider);
    final item = player.current;
    final controller = ref.read(playerControllerProvider.notifier);
    final audio = player.audio;
    final scheme = Theme.of(context).colorScheme;
    final settings = ref.watch(appSettingsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Плеер'),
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
                        content: Text(state.info ?? state.error ?? 'Last.fm'),
                      ),
                    );
                  },
            icon: const Icon(Icons.favorite_border_rounded),
          ),
          IconButton(
            key: const ValueKey('player-lyrics-toggle'),
            tooltip: 'Текст песни',
            onPressed: item == null ? null : controller.toggleLyrics,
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
      body: Container(
        decoration: settings.playerBackground == 'gradient'
            ? BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    scheme.primary.withValues(alpha: 0.16),
                    Colors.transparent,
                  ],
                ),
              )
            : null,
        child: item == null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    'Ничего не играет. Выберите трек в медиатеке, найдите песню в YouTube Music или включите радиостанцию.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.6),
                      height: 1.4,
                    ),
                  ),
                ),
              )
            : SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          height: 240,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(26),
                            gradient: LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [
                                Color.lerp(
                                  scheme.primary,
                                  const Color(0xFF101A33),
                                  0.35,
                                )!,
                                const Color(0xFF0B0F17),
                                scheme.secondary.withValues(alpha: 0.45),
                              ],
                            ),
                          ),
                          child: const Icon(
                            Icons.album_rounded,
                            size: 116,
                            color: Colors.white70,
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          item.title,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          item.artists.isEmpty
                              ? 'Неизвестный исполнитель'
                              : item.artists.join(', '),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 15,
                            color: Colors.white.withValues(alpha: 0.72),
                          ),
                        ),
                        if (item.album != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              item.album!,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Colors.white.withValues(alpha: 0.45),
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            if (item.sourceBadge != null)
                              _Badge(item.sourceBadge!),
                            if (item.codecLabel != null)
                              _Badge(item.codecLabel!),
                            if (item.bitrateKbps != null &&
                                item.bitrateKbps! > 0)
                              _Badge('${item.bitrateKbps} kbps'),
                            if (audio.detectedFormat != null)
                              _Badge('libmpv: ${audio.detectedFormat}'),
                            if (audio.detectedSampleRateHz != null)
                              _Badge(
                                '${(audio.detectedSampleRateHz! / 1000).toStringAsFixed(1)} kHz',
                              ),
                            if (item.cue != null)
                              _Badge('CUE ${item.cue!.trackNumber}'),
                          ],
                        ),
                        const AudioVisualizer(),
                        if (player.error != null || audio.error != null) ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.redAccent.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: Colors.redAccent.withValues(alpha: 0.35),
                              ),
                            ),
                            child: Text(
                              player.error ?? audio.error!,
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        ],
                        const SizedBox(height: 18),
                        Slider(
                          key: const ValueKey('player-progress'),
                          min: 0,
                          max:
                              (audio.duration.inMilliseconds > 0
                                      ? audio.duration.inMilliseconds
                                      : 1)
                                  .toDouble(),
                          value: audio.position.inMilliseconds
                              .clamp(
                                0,
                                audio.duration.inMilliseconds > 0
                                    ? audio.duration.inMilliseconds
                                    : 1,
                              )
                              .toDouble(),
                          onChanged: (value) => controller.seek(
                            Duration(milliseconds: value.round()),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(formatDuration(audio.position)),
                              Text(formatDuration(audio.duration)),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IconButton(
                              tooltip: '−15 секунд',
                              onPressed: () => controller.seekBy(
                                const Duration(seconds: -15),
                              ),
                              icon: const Icon(Icons.replay_10_rounded),
                            ),
                            IconButton(
                              key: const ValueKey('player-prev'),
                              tooltip: 'Предыдущий',
                              onPressed: controller.previous,
                              icon: const Icon(
                                Icons.skip_previous_rounded,
                                size: 34,
                              ),
                            ),
                            const SizedBox(width: 6),
                            SizedBox(
                              width: 72,
                              height: 72,
                              child: FilledButton(
                                key: const ValueKey('player-play-pause'),
                                style: FilledButton.styleFrom(
                                  shape: const CircleBorder(),
                                  padding: EdgeInsets.zero,
                                ),
                                onPressed: player.loading
                                    ? null
                                    : controller.togglePlayPause,
                                child: player.loading || audio.buffering
                                    ? const SizedBox(
                                        width: 24,
                                        height: 24,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2.5,
                                        ),
                                      )
                                    : Icon(
                                        audio.playing
                                            ? Icons.pause_rounded
                                            : Icons.play_arrow_rounded,
                                        size: 38,
                                      ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            IconButton(
                              key: const ValueKey('player-next'),
                              tooltip: 'Следующий',
                              onPressed: controller.next,
                              icon: const Icon(
                                Icons.skip_next_rounded,
                                size: 34,
                              ),
                            ),
                            IconButton(
                              tooltip: '+30 секунд',
                              onPressed: () => controller.seekBy(
                                const Duration(seconds: 30),
                              ),
                              icon: const Icon(Icons.forward_30_rounded),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            const Icon(Icons.volume_up_rounded, size: 20),
                            Expanded(
                              child: Slider(
                                min: 0,
                                max: 1,
                                value: player.volume,
                                onChanged: controller.setVolume,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          alignment: WrapAlignment.center,
                          children: [
                            ActionChip(
                              key: const ValueKey('player-sleep-15'),
                              avatar: const Icon(
                                Icons.bedtime_rounded,
                                size: 16,
                              ),
                              label: const Text('Сон 15 мин'),
                              onPressed: () => controller.setSleepTimer(
                                const Duration(minutes: 15),
                              ),
                            ),
                            ActionChip(
                              key: const ValueKey('player-sleep-30'),
                              label: const Text('30 мин'),
                              onPressed: () => controller.setSleepTimer(
                                const Duration(minutes: 30),
                              ),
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
                                avatar: const Icon(
                                  Icons.close_rounded,
                                  size: 16,
                                ),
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
                                avatar: const Icon(
                                  Icons.more_time_rounded,
                                  size: 16,
                                ),
                                label: Text(
                                  player.sleepExtends > 0
                                      ? '+5 мин (${player.sleepExtends})'
                                      : '+5 мин',
                                ),
                                onPressed: () => controller.extendSleepTimer(
                                  const Duration(minutes: 5),
                                ),
                              ),
                          ],
                        ),
                        const PlayerLyricsPanel(),
                        if (player.queue.length > 1) ...[
                          const SizedBox(height: 16),
                          Text(
                            'Очередь · ${player.queue.length}',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 8),
                          for (var i = 0; i < player.queue.length; i++)
                            MediaTile(
                              title: player.queue[i].title,
                              subtitle: player.queue[i].artists.isEmpty
                                  ? 'Неизвестный исполнитель'
                                  : player.queue[i].artists.join(', '),
                              badges: [
                                if (player.queue[i].sourceBadge != null)
                                  player.queue[i].sourceBadge!,
                                '${i + 1}',
                              ],
                              trailingText: player.queue[i].duration == null
                                  ? null
                                  : formatDuration(player.queue[i].duration!),
                              highlighted: i == player.currentIndex,
                              onTap: () => controller.jumpTo(i),
                            ),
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

class _Badge extends StatelessWidget {
  const _Badge(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
      ),
      child: Text(
        label,
        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
      ),
    );
  }
}
