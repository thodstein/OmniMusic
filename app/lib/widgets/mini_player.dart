import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/player/player_controller.dart';
import 'media_tile.dart';

/// Persistent compact player docked above the navigation bar (mobile) or at the bottom (desktop).
class MiniPlayer extends ConsumerWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = ref.watch(playerControllerProvider);
    final current = player.current;
    if (current == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final audio = player.audio;
    final errorText = player.error ?? audio.error;
    final durationMs = audio.duration.inMilliseconds;
    final positionMs = audio.position.inMilliseconds.clamp(
      0,
      durationMs > 0 ? durationMs : 1,
    );

    return Material(
      key: const ValueKey('mini-player'),
      color: const Color(0xFF0F1522),
      child: InkWell(
        onTap: () => context.push('/player'),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LinearProgressIndicator(
              minHeight: 2,
              value: durationMs > 0 ? positionMs / durationMs : null,
              backgroundColor: Colors.white.withValues(alpha: 0.06),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              child: Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      gradient: LinearGradient(
                        colors: [
                          scheme.primary.withValues(alpha: 0.65),
                          scheme.secondary.withValues(alpha: 0.35),
                        ],
                      ),
                    ),
                    child: const Icon(Icons.graphic_eq_rounded, size: 20),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          current.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(height: 1),
                        if (errorText != null && errorText.trim().isNotEmpty)
                          Semantics(
                            liveRegion: true,
                            label: 'Ошибка воспроизведения: $errorText',
                            child: Text(
                              errorText,
                              key: const ValueKey('mini-error'),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.redAccent,
                                fontSize: 11.5,
                                height: 1.25,
                              ),
                            ),
                          )
                        else
                          Text(
                            [
                              if (current.artists.isNotEmpty)
                                current.artists.join(', '),
                              if (current.codecLabel != null)
                                current.codecLabel!,
                              if (current.bitrateKbps != null &&
                                  current.bitrateKbps! > 0)
                                '${current.bitrateKbps} kbps',
                              if (audio.detectedSampleRateHz != null)
                                '${(audio.detectedSampleRateHz! / 1000).toStringAsFixed(1)} kHz',
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.56),
                              fontSize: 11.5,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (errorText != null && errorText.trim().isNotEmpty)
                    Semantics(
                      button: true,
                      label: 'Повторить воспроизведение',
                      child: IconButton(
                        key: const ValueKey('mini-retry'),
                        tooltip: 'Повторить',
                        onPressed: () => ref
                            .read(playerControllerProvider.notifier)
                            .retryCurrent(),
                        icon: const Icon(Icons.refresh_rounded),
                      ),
                    )
                  else if (player.loading || audio.buffering)
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  else
                    Semantics(
                      button: true,
                      label: audio.playing ? 'Пауза' : 'Играть',
                      child: IconButton(
                        key: const ValueKey('mini-play-pause'),
                        tooltip: audio.playing ? 'Пауза' : 'Играть',
                        onPressed: () => ref
                            .read(playerControllerProvider.notifier)
                            .togglePlayPause(),
                        icon: Icon(
                          audio.playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                        ),
                      ),
                    ),
                  IconButton(
                    key: const ValueKey('mini-next'),
                    tooltip: 'Следующий трек',
                    onPressed: () =>
                        ref.read(playerControllerProvider.notifier).next(),
                    icon: const Icon(Icons.skip_next_rounded),
                  ),
                  Text(
                    '${formatDuration(audio.position)} / ${formatDuration(audio.duration)}',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.44),
                      fontSize: 10.5,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
