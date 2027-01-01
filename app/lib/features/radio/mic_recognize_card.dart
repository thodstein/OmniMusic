import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import 'mic_recognize_controller.dart';

/// Microphone track recognition card for Radio Tools: records a short clip, fingerprints
/// it with the built-in Chromaprint and resolves it through AcoustID.
class MicRecognizeCard extends ConsumerStatefulWidget {
  const MicRecognizeCard({super.key});

  @override
  ConsumerState<MicRecognizeCard> createState() => _MicRecognizeCardState();
}

class _MicRecognizeCardState extends ConsumerState<MicRecognizeCard> {
  /// The controller outlives this card (its provider is not auto-disposed), so the
  /// notifier is cached during [build] to stop an active recording from [dispose],
  /// where `ref` is no longer usable.
  MicRecognizeController? _controller;

  @override
  void dispose() {
    final controller = _controller;
    if (controller != null) {
      unawaited(controller.abortOnDispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(micRecognizeControllerProvider);
    final controller = ref.read(micRecognizeControllerProvider.notifier);
    _controller = controller;
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;

    final recording = state.phase == MicRecognizePhase.recording;
    final processing = state.phase == MicRecognizePhase.processing;
    final canStart = !recording && !processing;
    final canCancel = recording || processing;

    final status = switch (state.phase) {
      MicRecognizePhase.idle => context.trArgs(
        'Готово к записи: нажмите «Записать {0} с».',
        [state.maxSeconds],
      ),
      MicRecognizePhase.recording => context.trArgs('Запись: {0} / {1} с', [
        state.elapsedSeconds.toStringAsFixed(1),
        state.maxSeconds,
      ]),
      MicRecognizePhase.processing => context.tr(
        'Распознавание: Chromaprint + AcoustID…',
      ),
      MicRecognizePhase.matched => context.tr('Трек распознан'),
      MicRecognizePhase.error => context.tr('Ошибка распознавания'),
    };
    final progress = (switch (state.phase) {
      MicRecognizePhase.recording =>
        state.maxSeconds <= 0
            ? 0.0
            : state.elapsedMs / (state.maxSeconds * 1000),
      MicRecognizePhase.processing => 1.0,
      _ => 0.0,
    }).clamp(0.0, 1.0).toDouble();

    final result = state.result;
    final error = state.error;
    final title = state.resultTitle;
    final artists = state.resultArtists;
    final album = state.resultAlbum;
    final score = state.resultScoreText;
    final resultLine = [
      if (title.isNotEmpty && artists.isNotEmpty)
        '$title — $artists'
      else if (title.isNotEmpty)
        title
      else
        artists,
      if (album.isNotEmpty) album,
      if (score.isNotEmpty) 'score $score',
    ].where((part) => part.isNotEmpty).join(' · ');

    return Container(
      key: const ValueKey('mic-recognize-card'),
      padding: const EdgeInsets.all(OmniSpace.lg),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.06)
            : scheme.surfaceContainerHigh.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.06),
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(OmniRadii.md),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      scheme.primary.withValues(alpha: 0.26),
                      scheme.primary.withValues(alpha: 0.08),
                    ],
                  ),
                ),
                child: Icon(Icons.mic_rounded, size: 19, color: scheme.primary),
              ),
              const SizedBox(width: OmniSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('Распознать по микрофону'),
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.1,
                        color: foreground,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      context.trArgs(
                        'Запишите {0} с музыки — встроенный Chromaprint и AcoustID определят трек.',
                        [state.maxSeconds],
                      ),
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.lg),
          Text(
            status,
            key: const ValueKey('mic-recognize-status'),
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: state.phase == MicRecognizePhase.error
                  ? scheme.error
                  : foreground,
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          ClipRRect(
            borderRadius: BorderRadius.circular(OmniRadii.pill),
            child: LinearProgressIndicator(
              key: const ValueKey('mic-recognize-level'),
              value: recording ? state.level : 0.0,
              minHeight: 8,
              backgroundColor: foreground.withValues(alpha: 0.08),
              color: scheme.primary,
            ),
          ),
          const SizedBox(height: OmniSpace.xs),
          ClipRRect(
            borderRadius: BorderRadius.circular(OmniRadii.pill),
            child: LinearProgressIndicator(
              key: const ValueKey('mic-recognize-progress'),
              value: progress,
              minHeight: 4,
              backgroundColor: foreground.withValues(alpha: 0.06),
              color: scheme.tertiary,
            ),
          ),
          const SizedBox(height: OmniSpace.md),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.sm,
            children: [
              FilledButton.icon(
                key: const ValueKey('mic-recognize-start'),
                onPressed: canStart ? () => controller.start() : null,
                icon: const Icon(Icons.mic_rounded, size: 18),
                label: Text(
                  context.trArgs('Записать {0} с', [state.maxSeconds]),
                ),
              ),
              FilledButton.tonalIcon(
                key: const ValueKey('mic-recognize-stop'),
                onPressed: recording
                    ? () => controller.stopAndRecognize()
                    : null,
                icon: const Icon(Icons.stop_rounded, size: 18),
                label: Text(context.tr('Остановить и распознать')),
              ),
              OutlinedButton.icon(
                key: const ValueKey('mic-recognize-cancel'),
                onPressed: canCancel ? () => controller.cancel() : null,
                icon: const Icon(Icons.close_rounded, size: 18),
                label: Text(context.tr('Отмена')),
              ),
            ],
          ),
          if (error != null) ...[
            const SizedBox(height: OmniSpace.md),
            Container(
              padding: const EdgeInsets.all(OmniSpace.md),
              decoration: BoxDecoration(
                color: scheme.error.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(OmniRadii.md),
                border: Border.all(color: scheme.error.withValues(alpha: 0.28)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: 17,
                    color: scheme.error,
                  ),
                  const SizedBox(width: OmniSpace.sm),
                  Expanded(
                    child: Text(
                      context.tr(error),
                      key: const ValueKey('mic-recognize-error'),
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: scheme.error,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (result != null) ...[
            const SizedBox(height: OmniSpace.md),
            Container(
              padding: const EdgeInsets.all(OmniSpace.md),
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.04)
                    : scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(OmniRadii.md),
                border: Border.all(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.06)
                      : Colors.black.withValues(alpha: 0.05),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.fingerprint_rounded,
                        size: 17,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: OmniSpace.sm),
                      Expanded(
                        child: Text(
                          resultLine,
                          key: const ValueKey('mic-recognize-result'),
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.35,
                            fontWeight: FontWeight.w600,
                            color: foreground,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: OmniSpace.sm),
                  FilledButton.tonalIcon(
                    key: const ValueKey('mic-recognize-play'),
                    onPressed: state.playBusy
                        ? null
                        : () => controller.playMatched(),
                    icon: Icon(
                      state.playBusy
                          ? Icons.hourglass_top_rounded
                          : Icons.play_arrow_rounded,
                      size: 18,
                    ),
                    label: Text(context.tr('Найти и включить')),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
