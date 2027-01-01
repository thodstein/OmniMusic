import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../core/artwork_palette.dart';
import '../core/l10n.dart';
import '../core/omni_tokens.dart';
import '../core/source_labels.dart';
import '../features/player/player_controller.dart';
import 'omni_artwork.dart';

/// Persistent player dock: a floating frosted-glass capsule on phones, or a full desktop
/// transport dock (artwork + metadata, transport + progress, lyrics/volume/expand)
/// when the window is wide enough for the desktop shell.
///
/// Both variants are tinted by the dominant colour of the current artwork so the dock blends
/// into the "now playing" mood (Yandex Music / Spotify capsule treatment).
class MiniPlayer extends ConsumerWidget {
  const MiniPlayer({super.key, this.forceCompact = false});

  /// Always render the compact frosted-glass capsule even on wide windows
  /// (used by the draggable floating mini-player overlay).
  final bool forceCompact;

  static const double _desktopBreakpoint = 1180;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = ref.watch(playerControllerProvider);
    final current = player.current;
    if (current == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final palette = ref.watch(artworkPaletteProvider);
    final hasCover = current.coverUrl?.trim().isNotEmpty ?? false;
    final seed = (hasCover ? palette : null) ?? scheme.primary;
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
    final buffering = player.loading || audio.buffering;
    final subtitle = [
      if (current.artists.isNotEmpty) current.artists.join(', '),
      if (current.codecLabel != null) current.codecLabel!,
      if (current.bitrateKbps != null && current.bitrateKbps! > 0)
        '${current.bitrateKbps} kbps',
      if (audio.detectedSampleRateHz != null)
        '${(audio.detectedSampleRateHz! / 1000).toStringAsFixed(1)} kHz',
    ].join(' · ');
    final desktop =
        !forceCompact && MediaQuery.sizeOf(context).width >= _desktopBreakpoint;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final aurora = OmniPalette.aurora(seed);
    final accent = aurora[0];
    final accentEnd = aurora[1];

    void openPlayer() => context.push('/player');

    Widget errorSemantics({required bool compact}) {
      return Semantics(
        liveRegion: true,
        label: context.trArgs('Ошибка воспроизведения: {0}', [errorText]),
        child: Container(
          key: const ValueKey('mini-error'),
          padding: compact ? const EdgeInsets.only(top: 1) : EdgeInsets.zero,
          child: Text(
            errorText != null ? context.tr(errorText) : '',
            maxLines: compact ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: scheme.error,
              fontSize: 11.5,
              height: 1.25,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      );
    }

    Widget retryButton() {
      return Semantics(
        button: true,
        label: context.tr('Повторить воспроизведение'),
        child: TextButton(
          key: const ValueKey('mini-retry'),
          onPressed: controller.retryCurrent,
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 36),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            backgroundColor: scheme.error.withValues(alpha: 0.12),
            foregroundColor: scheme.error,
          ),
          child: Text(context.tr('Повторить')),
        ),
      );
    }

    Widget animatedPlayIcon(double size, Color color) {
      return AnimatedSwitcher(
        duration: reduceMotion ? Duration.zero : OmniMotion.fast,
        switchInCurve: OmniMotion.emphasized,
        switchOutCurve: OmniMotion.emphasized,
        transitionBuilder: (child, animation) {
          return ScaleTransition(
            scale: animation,
            child: FadeTransition(opacity: animation, child: child),
          );
        },
        child: Icon(
          audio.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          key: ValueKey<bool>(audio.playing),
          color: color,
          size: size,
        ),
      );
    }

    Widget playPauseButton() {
      final onAccent = accent.computeLuminance() > 0.55
          ? const Color(0xFF0A0C12)
          : Colors.white;
      return Semantics(
        button: true,
        label: audio.playing ? context.tr('Пауза') : context.tr('Играть'),
        child: Tooltip(
          message: audio.playing ? context.tr('Пауза') : context.tr('Играть'),
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: accent.withValues(alpha: 0.50),
                  blurRadius: 16,
                  spreadRadius: -2,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Material(
              color: Colors.transparent,
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: Ink(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [accent, accentEnd],
                  ),
                ),
                child: InkWell(
                  key: const ValueKey('mini-play-pause'),
                  customBorder: const CircleBorder(),
                  onTap: player.loading ? null : controller.togglePlayPause,
                  child: Center(
                    child: buffering
                        ? SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: onAccent,
                            ),
                          )
                        : animatedPlayIcon(24, onAccent),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget buildCompactBar() {
      final glassBase = isDark
          ? const Color(0xFF0B0F17)
          : scheme.surfaceContainerHigh;
      final tintA = Color.alphaBlend(
        accent.withValues(alpha: isDark ? 0.32 : 0.16),
        glassBase,
      ).withValues(alpha: 0.94);
      final tintB = Color.alphaBlend(
        accentEnd.withValues(alpha: isDark ? 0.20 : 0.10),
        glassBase,
      ).withValues(alpha: 0.88);
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
        child: OmniGlass(
          key: const ValueKey('mini-player'),
          borderRadius: BorderRadius.circular(26),
          blurSigma: 24,
          borderColor: accent.withValues(alpha: isDark ? 0.30 : 0.18),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [tintA, tintB],
          ),
          shadows: OmniShadows.floating(accent, dark: isDark),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(26),
                onTap: openPlayer,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 6, 4),
                  child: Row(
                    children: [
                      OmniArtwork(
                        url: current.coverUrl,
                        size: 46,
                        radius: 14,
                        fallbackIcon: Icons.graphic_eq_rounded,
                        heroTag: 'now-playing-art',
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
                                fontWeight: FontWeight.w600,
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
                                  fontSize: 12,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (errorText != null) ...[
                        const SizedBox(width: 4),
                        retryButton(),
                      ] else ...[
                        const SizedBox(width: 4),
                        playPauseButton(),
                        IconButton(
                          key: const ValueKey('mini-next'),
                          tooltip: context.tr('Следующий'),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                            width: 44,
                            height: 44,
                          ),
                          style: IconButton.styleFrom(
                            backgroundColor: scheme.onSurface.withValues(
                              alpha: 0.07,
                            ),
                            shape: const CircleBorder(),
                            foregroundColor: scheme.onSurface,
                          ),
                          onPressed: controller.next,
                          icon: const Icon(Icons.skip_next_rounded, size: 24),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                child: _MiniProgressLine(
                  value: progress,
                  color: accent,
                  trackColor: scheme.onSurface.withValues(alpha: 0.12),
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
          localizedSourceBadge(
            current.sourceBadge!,
            tr: context.tr,
            trArgs: context.trArgs,
          ),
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
        activeTrackColor: accent,
        inactiveTrackColor: scheme.onSurface.withValues(alpha: 0.14),
        thumbColor: accent,
        overlayColor: accent.withValues(alpha: 0.16),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
      );
      final dockBase = isDark
          ? Color.alphaBlend(
              accent.withValues(alpha: 0.06),
              const Color(0xFF070A10),
            )
          : scheme.surfaceContainerLow;

      return SizedBox(
        height: 80,
        child: Material(
          key: const ValueKey('mini-player'),
          color: Colors.transparent,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: [
                  Color.alphaBlend(
                    accent.withValues(alpha: isDark ? 0.20 : 0.10),
                    dockBase,
                  ),
                  dockBase,
                  Color.alphaBlend(
                    accentEnd.withValues(alpha: isDark ? 0.14 : 0.08),
                    dockBase,
                  ),
                ],
              ),
              border: Border(
                top: BorderSide(
                  color: accent.withValues(alpha: 0.28),
                  width: 1,
                ),
              ),
              boxShadow: [
                BoxShadow(
                  color: accent.withValues(alpha: isDark ? 0.16 : 0.08),
                  blurRadius: 28,
                  spreadRadius: -10,
                  offset: const Offset(0, -8),
                ),
              ],
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 320,
                  child: InkWell(
                    onTap: openPlayer,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        OmniSpace.lg,
                        0,
                        OmniSpace.sm,
                        0,
                      ),
                      child: Row(
                        children: [
                          OmniArtwork(
                            url: current.coverUrl,
                            size: 52,
                            radius: 14,
                            fallbackIcon: Icons.graphic_eq_rounded,
                            heroTag: 'now-playing-art',
                          ),
                          const SizedBox(width: OmniSpace.md),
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
                                    fontWeight: FontWeight.w600,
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
                    padding: const EdgeInsets.symmetric(
                      horizontal: OmniSpace.lg,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IconButton(
                              key: const ValueKey('mini-prev'),
                              tooltip: context.tr('Предыдущий'),
                              onPressed: controller.previous,
                              icon: const Icon(Icons.skip_previous_rounded),
                            ),
                            const SizedBox(width: OmniSpace.sm),
                            playPauseButton(),
                            const SizedBox(width: OmniSpace.sm),
                            IconButton(
                              key: const ValueKey('mini-next'),
                              tooltip: context.tr('Следующий'),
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
                  padding: const EdgeInsets.only(right: OmniSpace.md),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (errorText != null) retryButton(),
                      IconButton(
                        key: const ValueKey('mini-lyrics'),
                        tooltip: context.tr('Текст'),
                        onPressed: controller.toggleLyrics,
                        icon: Icon(
                          player.lyricsVisible
                              ? Icons.lyrics_rounded
                              : Icons.lyrics_outlined,
                          color: player.lyricsVisible ? accent : null,
                        ),
                      ),
                      Icon(
                        Icons.volume_up_rounded,
                        size: 20,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: OmniSpace.xxs),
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
                      const SizedBox(width: OmniSpace.xxs),
                      IconButton(
                        key: const ValueKey('mini-expand'),
                        tooltip: context.tr('Открыть плеер'),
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
      label: context.trArgs('Открыть плеер: {0}', [current.title]),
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

/// Thin glowing progress line that hugs the bottom edge of the floating capsule.
class _MiniProgressLine extends StatelessWidget {
  const _MiniProgressLine({
    required this.value,
    required this.color,
    required this.trackColor,
  });

  final double? value;
  final Color color;
  final Color trackColor;

  @override
  Widget build(BuildContext context) {
    final v = (value ?? 0).clamp(0.0, 1.0);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.55),
            blurRadius: 10,
            spreadRadius: -2,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        child: LinearProgressIndicator(
          key: const ValueKey('mini-progress'),
          minHeight: 3,
          value: v,
          backgroundColor: trackColor,
          valueColor: AlwaysStoppedAnimation<Color>(color),
        ),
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
