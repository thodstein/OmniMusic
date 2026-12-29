import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_settings.dart';
import '../../widgets/media_tile.dart';
import 'player_controller.dart';

/// Simplified high-contrast Car Mode UI with large touch targets and minimal controls.
class CarModePage extends ConsumerWidget {
  const CarModePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = ref.watch(playerControllerProvider);
    final controller = ref.read(playerControllerProvider.notifier);
    final item = player.current;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      key: const ValueKey('car-mode-page'),
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Car Mode'),
        actions: [
          IconButton(
            key: const ValueKey('car-mode-exit'),
            tooltip: 'Выйти из Car Mode',
            onPressed: () =>
                ref.read(appSettingsProvider.notifier).setCarMode(false),
            icon: const Icon(Icons.directions_car_rounded),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFF0B0F17),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.35),
                  ),
                ),
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.music_note_rounded,
                      size: 96,
                      color: scheme.primary,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      item?.title ?? 'Нет трека',
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 32,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      item == null
                          ? 'Выберите трек или радиостанцию'
                          : item.artists.join(', '),
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 20,
                        color: Colors.white.withValues(alpha: 0.72),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '${formatDuration(player.audio.position)} / ${formatDuration(player.audio.duration)}',
                      style: const TextStyle(fontSize: 16),
                    ),
                    const SizedBox(height: 8),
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
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: _CarButton(
                    key: const ValueKey('car-prev'),
                    icon: Icons.skip_previous_rounded,
                    label: 'Назад',
                    onPressed: controller.previous,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: _CarButton(
                    key: const ValueKey('car-play-pause'),
                    icon: player.audio.playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    label: player.audio.playing ? 'Пауза' : 'Играть',
                    highlighted: true,
                    onPressed: controller.togglePlayPause,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _CarButton(
                    key: const ValueKey('car-next'),
                    icon: Icons.skip_next_rounded,
                    label: 'Вперёд',
                    onPressed: controller.next,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CarButton extends StatelessWidget {
  const _CarButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.highlighted = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 92,
      child: highlighted
          ? FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: scheme.primary,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
              onPressed: onPressed,
              icon: Icon(icon, size: 40),
              label: Text(
                label,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
            )
          : OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
              onPressed: onPressed,
              icon: Icon(icon, size: 34),
              label: Text(label, style: const TextStyle(fontSize: 15)),
            ),
    );
  }
}
