import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform_services.dart';
import '../../widgets/media_tile.dart';
import 'audio_visualizer.dart';
import 'player_controller.dart';

/// Compact HUD route used on Windows when the desktop window enters Mini-HUD mode.
class HudPage extends ConsumerWidget {
  const HudPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = ref.watch(playerControllerProvider);
    final controller = ref.read(playerControllerProvider.notifier);
    final item = player.current;
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          unawaited(
            ref.read(platformServicesProvider).setDesktopHud(enabled: false),
          );
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF000000),
        appBar: AppBar(
          toolbarHeight: 40,
          title: const Text('OmniMusic HUD', style: TextStyle(fontSize: 13)),
          actions: [
            IconButton(
              key: const ValueKey('hud-expand'),
              tooltip: 'Вернуть полное окно',
              onPressed: () async {
                await ref
                    .read(platformServicesProvider)
                    .setDesktopHud(enabled: false);
                if (context.mounted) context.go('/');
              },
              icon: const Icon(Icons.open_in_full_rounded, size: 18),
            ),
          ],
        ),
        body: item == null
            ? const Center(child: Text('Ничего не играет'))
            : Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.album_rounded,
                          color: scheme.primary,
                          size: 34,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 14,
                                ),
                              ),
                              Text(
                                item.artists.join(', '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: Colors.white.withValues(alpha: 0.65),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const AudioVisualizer(
                      height: 42,
                      bands: 24,
                      forceFull: true,
                    ),
                    const SizedBox(height: 4),
                    Slider(
                      min: 0,
                      max:
                          (player.audio.duration.inMilliseconds > 0
                                  ? player.audio.duration.inMilliseconds
                                  : 1)
                              .toDouble(),
                      value: player.audio.position.inMilliseconds
                          .clamp(
                            0,
                            player.audio.duration.inMilliseconds > 0
                                ? player.audio.duration.inMilliseconds
                                : 1,
                          )
                          .toDouble(),
                      onChanged: (v) =>
                          controller.seek(Duration(milliseconds: v.round())),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          formatDuration(player.audio.position),
                          style: const TextStyle(fontSize: 11),
                        ),
                        Text(
                          formatDuration(player.audio.duration),
                          style: const TextStyle(fontSize: 11),
                        ),
                      ],
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          onPressed: controller.previous,
                          icon: const Icon(Icons.skip_previous_rounded),
                        ),
                        IconButton(
                          key: const ValueKey('hud-play-pause'),
                          iconSize: 36,
                          onPressed: controller.togglePlayPause,
                          icon: Icon(
                            player.audio.playing
                                ? Icons.pause_circle_filled_rounded
                                : Icons.play_circle_filled_rounded,
                          ),
                        ),
                        IconButton(
                          onPressed: controller.next,
                          icon: const Icon(Icons.skip_next_rounded),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
