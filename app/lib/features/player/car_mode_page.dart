import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_settings.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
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
    final maxMs = player.audio.duration.inMilliseconds > 0
        ? player.audio.duration.inMilliseconds
        : 1;
    final positionMs = player.audio.position.inMilliseconds.clamp(0, maxMs);
    return Scaffold(
      key: const ValueKey('car-mode-page'),
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: const Text(
          'Car Mode',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
        ),
        actions: [
          IconButton(
            key: const ValueKey('car-mode-exit'),
            tooltip: context.tr('Выйти из Car Mode'),
            iconSize: 28,
            onPressed: () =>
                ref.read(appSettingsProvider.notifier).setCarMode(false),
            icon: const Icon(Icons.directions_car_rounded),
          ),
          const SizedBox(width: OmniSpace.xs),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  OmniSpace.lg,
                  OmniSpace.xs,
                  OmniSpace.lg,
                  OmniSpace.lg,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(OmniRadii.xxl),
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Color.lerp(
                                const Color(0xFF0B0F17),
                                scheme.primary,
                                0.38,
                              )!,
                              const Color(0xFF0B0F17),
                              Color.lerp(
                                const Color(0xFF0B0F17),
                                scheme.secondary,
                                0.22,
                              )!,
                            ],
                          ),
                          border: Border.all(
                            color: scheme.primary.withValues(alpha: 0.35),
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Stack(
                          children: [
                            Positioned(
                              right: -40,
                              top: -50,
                              child: IgnorePointer(
                                child: Container(
                                  width: 220,
                                  height: 220,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: Colors.white.withValues(alpha: 0.04),
                                  ),
                                ),
                              ),
                            ),
                            Center(
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.all(OmniSpace.xl),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: 92,
                                      height: 92,
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(
                                          OmniRadii.xl,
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
                                        boxShadow: [
                                          BoxShadow(
                                            color: scheme.primary.withValues(
                                              alpha: 0.40,
                                            ),
                                            blurRadius: 28,
                                            spreadRadius: -4,
                                            offset: const Offset(0, 12),
                                          ),
                                        ],
                                      ),
                                      child: Icon(
                                        item == null
                                            ? Icons.music_note_rounded
                                            : Icons.album_rounded,
                                        size: 46,
                                        color: scheme.onPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: OmniSpace.lg),
                                    Text(
                                      item?.title ?? context.tr('Нет трека'),
                                      textAlign: TextAlign.center,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 32,
                                        fontWeight: FontWeight.w900,
                                        letterSpacing: -0.5,
                                        height: 1.15,
                                        color: Colors.white,
                                      ),
                                    ),
                                    const SizedBox(height: OmniSpace.sm),
                                    Text(
                                      item == null
                                          ? context.tr(
                                              'Выберите трек или радиостанцию',
                                            )
                                          : item.artists.join(', '),
                                      textAlign: TextAlign.center,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 20,
                                        fontWeight: FontWeight.w500,
                                        color: Colors.white.withValues(
                                          alpha: 0.72,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: OmniSpace.lg),
                                    Text(
                                      '${formatDuration(player.audio.position)} / ${formatDuration(player.audio.duration)}',
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white.withValues(
                                          alpha: 0.82,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: OmniSpace.xs),
                                    SliderTheme(
                                      data: SliderTheme.of(context).copyWith(
                                        trackHeight: 6,
                                        thumbShape: const RoundSliderThumbShape(
                                          enabledThumbRadius: 11,
                                        ),
                                        overlayShape:
                                            const RoundSliderOverlayShape(
                                              overlayRadius: 22,
                                            ),
                                        activeTrackColor: scheme.primary,
                                        inactiveTrackColor: Colors.white
                                            .withValues(alpha: 0.18),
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
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    Row(
                      children: [
                        Expanded(
                          child: _CarButton(
                            key: const ValueKey('car-prev'),
                            icon: Icons.skip_previous_rounded,
                            label: context.tr('Назад'),
                            onPressed: controller.previous,
                          ),
                        ),
                        const SizedBox(width: OmniSpace.md),
                        Expanded(
                          flex: 2,
                          child: _CarButton(
                            key: const ValueKey('car-play-pause'),
                            icon: player.audio.playing
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            label: player.audio.playing
                                ? context.tr('Пауза')
                                : context.tr('Играть'),
                            highlighted: true,
                            onPressed: controller.togglePlayPause,
                          ),
                        ),
                        const SizedBox(width: OmniSpace.md),
                        Expanded(
                          child: _CarButton(
                            key: const ValueKey('car-next'),
                            icon: Icons.skip_next_rounded,
                            label: context.tr('Вперёд'),
                            onPressed: controller.next,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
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
    final radius = BorderRadius.circular(OmniRadii.xl);
    if (highlighted) {
      return SizedBox(
        height: 92,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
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
                blurRadius: 24,
                spreadRadius: -4,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: radius,
              onTap: onPressed,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 40, color: scheme.onPrimary),
                      const SizedBox(width: OmniSpace.sm),
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: scheme.onPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return SizedBox(
      height: 92,
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.white,
          backgroundColor: Colors.white.withValues(alpha: 0.05),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.18)),
          shape: RoundedRectangleBorder(borderRadius: radius),
          padding: const EdgeInsets.symmetric(horizontal: OmniSpace.sm),
        ),
        onPressed: onPressed,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 32),
            const SizedBox(height: OmniSpace.xxs),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    );
  }
}
