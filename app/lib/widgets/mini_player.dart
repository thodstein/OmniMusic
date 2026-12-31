import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../features/player/player_controller.dart';
import 'omni_artwork.dart';

/// Persistent player dock: a compact bar docked above the mobile navigation bar, or a full
/// desktop transport dock (artwork + metadata, transport + progress, lyrics/volume/expand)
/// when the window is wide enough for the desktop shell.
class MiniPlayer extends ConsumerWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = ref.watch(playerControllerProvider);
    final current = player.current;
    if (current == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final controller = ref.read(playerControllerProvider.notifier);
    final audio = player.audio;
    final rawError = player.error ?? audio.error;
    final errorText = rawError != null && rawError.trim().isNotEmpty
        ? rawError
        : null;
    final durationMs = audio.duration.inMilliseconds;
    final maxMs = durationMs > 0 ? durationMs : 1;
    final positionMs = audio.position.inMilliseconds.clamp(0, maxMs);
    final progress = durationMs > 0
        ? (positionMs / durationMs).clamp(0.0, 1.0)
        : null;
    final subtitle = [
      if (current.artists.isNotEmpty) current.artists.join(', '),
      if (current.codecLabel != null) current.codecLabel!,
      if (current.bitrateKbps != null && current.bitrateKbps! > 0)
        '${current.bitrateKbps} kbps',
      if (audio.detectedSampleRateHz != null)
        '${(audio.detectedSampleRateHz! / 1000).toStringAsFixed(1)} kHz',
    ].join(' · ');
    final desktop = MediaQuery.sizeOf(context).width >= 1180;

    void openPlayer() => context.push('/player');

    Widget errorSemantics({required bool compact}) {
      return Semantics(
        liveRegion: true,
        label: 'Ошибка воспроизведения: $errorText',
        child: Container(
          key: const ValueKey('mini-error'),
          padding: compact ? const EdgeInsets.only(top: 1) : EdgeInsets.zero,
          child: Text(
            errorText ?? '',
            maxLines: compact ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: scheme.error, fontSize: 11.5, height: 1.25),
          ),
        ),
      );
    }

    Widget retryButton() {
      return Semantics(
        button: true,
        label: 'Повторить воспроизведение',
        child: TextButton(
          key: const ValueKey('mini-retry'),
          onPressed: controller.retryCurrent,
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 36),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          child: const Text('Повторить'),
        ),
      );
    }

    Widget buildCompactBar() {
      return Material(
        key: const ValueKey('mini-player'),
        color: isDark ? const Color(0xFF0B1018) : scheme.surfaceContainerLow,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: scheme.outlineVariant, width: 1),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LinearProgressIndicator(
                minHeight: 2,
                value: progress ?? 0,
                backgroundColor: scheme.onSurface.withValues(alpha: 0.08),
              ),
              InkWell(
                onTap: openPlayer,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      OmniArtwork(
                        url: current.coverUrl,
                        size: 44,
                        radius: 10,
                        fallbackIcon: Icons.graphic_eq_rounded,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              current.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                                letterSpacing: -0.1,
                                color: scheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 1),
                            if (errorText != null)
                              errorSemantics(compact: true)
                            else
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                  fontSize: 11.5,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (errorText != null) ...[
                        const SizedBox(width: 4),
                        retryButton(),
                      ] else if (player.loading || audio.buffering)
                        const SizedBox(
                          width: 44,
                          height: 44,
                          child: Center(
                            child: SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                        )
                      else ...[
                        Semantics(
                          button: true,
                          label: audio.playing ? 'Пауза' : 'Играть',
                          child: IconButton(
                            key: const ValueKey('mini-play-pause'),
                            tooltip: audio.playing ? 'Пауза' : 'Играть',
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints.tightFor(
                              width: 44,
                              height: 44,
                            ),
                            onPressed: controller.togglePlayPause,
                            iconSize: 28,
                            icon: Icon(
                              audio.playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              color: scheme.primary,
                            ),
                          ),
                        ),
                        IconButton(
                          key: const ValueKey('mini-next'),
                          tooltip: 'Следующий',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                            width: 44,
                            height: 44,
                          ),
                          onPressed: controller.next,
                          icon: const Icon(Icons.skip_next_rounded),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    Widget buildDesktopDock() {
      final sourceParts = [
        if (current.sourceBadge != null &&
            current.sourceBadge!.trim().isNotEmpty)
          current.sourceBadge!,
        if (current.codecLabel != null && current.codecLabel!.trim().isNotEmpty)
          current.codecLabel!,
        if (current.bitrateKbps != null && current.bitrateKbps! > 0)
          '${current.bitrateKbps} kbps',
        if (audio.detectedSampleRateHz != null)
          '${(audio.detectedSampleRateHz! / 1000).toStringAsFixed(1)} kHz',
      ];
      final sourceLine = sourceParts.join(' · ');
      final artistsLine = current.artists.join(', ');
      final secondaryLine = artistsLine.isNotEmpty ? artistsLine : sourceLine;
      final timeStyle = TextStyle(
        color: scheme.onSurfaceVariant,
        fontSize: 11,
        fontWeight: FontWeight.w500,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
      final compactSliderTheme = SliderTheme.of(context).copyWith(
        trackHeight: 3,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
      );

      return SizedBox(
        height: 80,
        child: Material(
          key: const ValueKey('mini-player'),
          color: isDark ? const Color(0xFF070A10) : scheme.surfaceContainerLow,
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(
                  color: scheme.primary.withValues(alpha: 0.20),
                  width: 1,
                ),
              ),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 320,
                  child: InkWell(
                    onTap: openPlayer,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
                      child: Row(
                        children: [
                          OmniArtwork(
                            url: current.coverUrl,
                            size: 52,
                            radius: 12,
                            fallbackIcon: Icons.graphic_eq_rounded,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  current.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: -0.1,
                                    color: scheme.onSurface,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                if (errorText != null)
                                  errorSemantics(compact: false)
                                else
                                  Text(
                                    secondaryLine,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                if (sourceLine.isNotEmpty) ...[
                                  const SizedBox(height: 1),
                                  Text(
                                    sourceLine,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w500,
                                      color: scheme.onSurfaceVariant.withValues(
                                        alpha: 0.75,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IconButton(
                              key: const ValueKey('mini-prev'),
                              tooltip: 'Предыдущий',
                              onPressed: controller.previous,
                              icon: const Icon(Icons.skip_previous_rounded),
                            ),
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 44,
                              height: 44,
                              child: FilledButton(
                                key: const ValueKey('mini-play-pause'),
                                style: FilledButton.styleFrom(
                                  shape: const CircleBorder(),
                                  padding: EdgeInsets.zero,
                                  minimumSize: const Size(44, 44),
                                  maximumSize: const Size(44, 44),
                                  fixedSize: const Size(44, 44),
                                ),
                                onPressed: player.loading
                                    ? null
                                    : controller.togglePlayPause,
                                child: player.loading || audio.buffering
                                    ? SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2.2,
                                          color: scheme.onPrimary,
                                        ),
                                      )
                                    : Icon(
                                        audio.playing
                                            ? Icons.pause_rounded
                                            : Icons.play_arrow_rounded,
                                        size: 24,
                                      ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton(
                              key: const ValueKey('mini-next'),
                              tooltip: 'Следующий',
                              onPressed: controller.next,
                              icon: const Icon(Icons.skip_next_rounded),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Text(
                              _formatDuration(audio.position),
                              style: timeStyle,
                            ),
                            Expanded(
                              child: SizedBox(
                                height: 24,
                                child: SliderTheme(
                                  data: compactSliderTheme,
                                  child: Slider(
                                    key: const ValueKey('mini-progress'),
                                    min: 0,
                                    max: maxMs.toDouble(),
                                    value: positionMs.toDouble(),
                                    onChanged: durationMs > 0
                                        ? (value) => controller.seek(
                                            Duration(
                                              milliseconds: value.round(),
                                            ),
                                          )
                                        : null,
                                  ),
                                ),
                              ),
                            ),
                            Text(
                              _formatDuration(audio.duration),
                              style: timeStyle,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (errorText != null) retryButton(),
                      IconButton(
                        key: const ValueKey('mini-lyrics'),
                        tooltip: 'Текст',
                        onPressed: controller.toggleLyrics,
                        icon: Icon(
                          player.lyricsVisible
                              ? Icons.lyrics_rounded
                              : Icons.lyrics_outlined,
                          color: player.lyricsVisible ? scheme.primary : null,
                        ),
                      ),
                      Icon(
                        Icons.volume_up_rounded,
                        size: 20,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      SizedBox(
                        width: 96,
                        height: 24,
                        child: SliderTheme(
                          data: compactSliderTheme,
                          child: Slider(
                            key: const ValueKey('mini-volume'),
                            min: 0,
                            max: 1,
                            value: player.volume.clamp(0.0, 1.0),
                            onChanged: controller.setVolume,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        key: const ValueKey('mini-expand'),
                        tooltip: 'Открыть плеер',
                        onPressed: openPlayer,
                        icon: const Icon(Icons.open_in_full_rounded, size: 20),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Semantics(
      button: true,
      label: 'Открыть плеер: ${current.title}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragEnd: (details) {
          final velocity = details.primaryVelocity ?? 0;
          if (velocity < -250) openPlayer();
        },
        onHorizontalDragEnd: (details) {
          final velocity = details.primaryVelocity ?? 0;
          if (velocity < -400) {
            controller.next();
          } else if (velocity > 400) {
            controller.previous();
          }
        },
        child: desktop ? buildDesktopDock() : buildCompactBar(),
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
