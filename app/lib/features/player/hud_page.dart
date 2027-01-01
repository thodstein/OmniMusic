import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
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
    final maxMs = player.audio.duration.inMilliseconds > 0
        ? player.audio.duration.inMilliseconds
        : 1;
    final positionMs = player.audio.position.inMilliseconds.clamp(0, maxMs);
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
          toolbarHeight: 38,
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          titleSpacing: 12,
          title: Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: player.audio.playing
                      ? scheme.primary
                      : Colors.white.withValues(alpha: 0.32),
                  boxShadow: player.audio.playing
                      ? [
                          BoxShadow(
                            color: scheme.primary.withValues(alpha: 0.6),
                            blurRadius: 8,
                          ),
                        ]
                      : null,
                ),
              ),
              const SizedBox(width: OmniSpace.sm),
              const Text(
                'OmniMusic HUD',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.2,
                ),
              ),
            ],
          ),
          actions: [
            IconButton(
              key: const ValueKey('hud-expand'),
              tooltip: context.tr('Вернуть полное окно'),
              visualDensity: VisualDensity.compact,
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
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            scheme.primary.withValues(alpha: 0.30),
                            scheme.secondary.withValues(alpha: 0.16),
                          ],
                        ),
                      ),
                      child: Icon(
                        Icons.music_off_rounded,
                        size: 22,
                        color: scheme.primary,
                      ),
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    Text(
                      context.tr('Ничего не играет'),
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.white.withValues(alpha: 0.72),
                      ),
                    ),
                  ],
                ),
              )
            : LayoutBuilder(
                builder: (context, constraints) {
                  final compact =
                      constraints.maxHeight < 230 || constraints.maxWidth < 380;
                  return SingleChildScrollView(
                    physics: compact
                        ? const NeverScrollableScrollPhysics()
                        : const ClampingScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(
                      compact ? OmniSpace.sm : OmniSpace.md,
                      0,
                      compact ? OmniSpace.sm : OmniSpace.md,
                      compact ? OmniSpace.sm : OmniSpace.md,
                    ),
                    child: Container(
                      padding: EdgeInsets.all(
                        compact ? OmniSpace.sm : OmniSpace.md,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(
                          compact ? OmniRadii.lg : OmniRadii.xl,
                        ),
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            Color.lerp(
                              const Color(0xFF0B0F17),
                              scheme.primary,
                              0.24,
                            )!,
                            const Color(0xFF0B0F17),
                          ],
                        ),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.10),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: compact ? 34 : 42,
                                height: compact ? 34 : 42,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(
                                    compact ? OmniRadii.sm : OmniRadii.md,
                                  ),
                                  gradient: LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [
                                      scheme.primary,
                                      Color.lerp(
                                        scheme.primary,
                                        scheme.secondary,
                                        0.75,
                                      )!,
                                    ],
                                  ),
                                ),
                                child: Icon(
                                  Icons.album_rounded,
                                  size: compact ? 18 : 22,
                                  color: scheme.onPrimary,
                                ),
                              ),
                              const SizedBox(width: OmniSpace.sm),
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
                                        fontWeight: FontWeight.w800,
                                        fontSize: compact ? 13 : 14.5,
                                        letterSpacing: -0.2,
                                        color: Colors.white,
                                      ),
                                    ),
                                    Text(
                                      item.artists.join(', '),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: compact ? 10.5 : 11.5,
                                        color: Colors.white.withValues(
                                          alpha: 0.66,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (compact) ...[
                                IconButton(
                                  tooltip: context.tr('Предыдущий трек'),
                                  visualDensity: VisualDensity.compact,
                                  onPressed: controller.previous,
                                  icon: const Icon(
                                    Icons.skip_previous_rounded,
                                    size: 22,
                                  ),
                                ),
                                _HudPlayButton(
                                  key: const ValueKey('hud-play-pause'),
                                  playing: player.audio.playing,
                                  size: 38,
                                  onPressed: controller.togglePlayPause,
                                ),
                                IconButton(
                                  tooltip: context.tr('Следующий трек'),
                                  visualDensity: VisualDensity.compact,
                                  onPressed: controller.next,
                                  icon: const Icon(
                                    Icons.skip_next_rounded,
                                    size: 22,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          AudioVisualizer(
                            height: compact ? 22 : 42,
                            bands: 24,
                            forceFull: true,
                          ),
                          SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              trackHeight: compact ? 3 : 4,
                              thumbShape: RoundSliderThumbShape(
                                enabledThumbRadius: compact ? 5 : 6,
                              ),
                              overlayShape: RoundSliderOverlayShape(
                                overlayRadius: compact ? 10 : 14,
                              ),
                              activeTrackColor: scheme.primary,
                              inactiveTrackColor: Colors.white.withValues(
                                alpha: 0.14,
                              ),
                              thumbColor: Colors.white,
                            ),
                            child: Slider(
                              min: 0,
                              max: maxMs.toDouble(),
                              value: positionMs.toDouble(),
                              onChanged: (v) => controller.seek(
                                Duration(milliseconds: v.round()),
                              ),
                            ),
                          ),
                          Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: compact ? 6 : 10,
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  formatDuration(player.audio.position),
                                  style: TextStyle(
                                    fontSize: compact ? 10 : 11,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white.withValues(alpha: 0.62),
                                  ),
                                ),
                                Text(
                                  formatDuration(player.audio.duration),
                                  style: TextStyle(
                                    fontSize: compact ? 10 : 11,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white.withValues(alpha: 0.62),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (!compact) ...[
                            const SizedBox(height: OmniSpace.xs),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                IconButton(
                                  tooltip: context.tr('Предыдущий трек'),
                                  onPressed: controller.previous,
                                  icon: const Icon(
                                    Icons.skip_previous_rounded,
                                    size: 28,
                                  ),
                                ),
                                const SizedBox(width: OmniSpace.sm),
                                _HudPlayButton(
                                  key: const ValueKey('hud-play-pause'),
                                  playing: player.audio.playing,
                                  size: 52,
                                  onPressed: controller.togglePlayPause,
                                ),
                                const SizedBox(width: OmniSpace.sm),
                                IconButton(
                                  tooltip: context.tr('Следующий трек'),
                                  onPressed: controller.next,
                                  icon: const Icon(
                                    Icons.skip_next_rounded,
                                    size: 28,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
      ),
    );
  }
}

class _HudPlayButton extends StatelessWidget {
  const _HudPlayButton({
    super.key,
    required this.playing,
    required this.onPressed,
    this.size = 44,
  });

  final bool playing;
  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        onTap: onPressed,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                scheme.primary,
                Color.lerp(scheme.primary, scheme.secondary, 0.75)!,
              ],
            ),
            boxShadow: [
              BoxShadow(
                color: scheme.primary.withValues(alpha: 0.42),
                blurRadius: 14,
                spreadRadius: -3,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Icon(
            playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            size: size * 0.58,
            color: scheme.onPrimary,
          ),
        ),
      ),
    );
  }
}
