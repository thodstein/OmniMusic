import 'dart:async';

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_settings.dart';
import '../../core/core_bridge.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../core/secret_store.dart';
import '../../src/rust/api.dart' as rust;
import '../vpn/vpn_controller.dart';
import 'lyrics_rich.dart';
import 'player_controller.dart';

const _translationLanguages = <(String, String)>[
  ('ru', 'Русский'),
  ('en', 'English'),
  ('de', 'Deutsch'),
  ('es', 'Español'),
  ('fr', 'Français'),
];

/// A SponsorBlock skip range starting before this threshold (1 s) is the track intro.
const int kLyricsAutoOffsetIntroStartThresholdMs = 1000;

/// The first lyric line must start at least this much before the intro end to count as
/// "inside the intro".
const int kLyricsAutoOffsetFirstLineLeadMs = 1000;

/// Tolerance when comparing `trackDuration - skippedTotal` with the lyrics duration.
const int kLyricsAutoOffsetDurationToleranceMs = 4000;

/// Automatic lyrics offset for SponsorBlock-skipped intros (Muzify `LyricsStore.autoOffset`).
///
/// * `introEndMs` is the end of the first skip range starting before 1 s (`0` when absent).
/// * Synced lyrics whose first line starts inside the intro (`firstLineMs < introEnd - 1 s`)
///   were timed for the audio-only version, so they shift by the whole intro.
/// * Otherwise the shortened playback duration (`trackDurationMs - skippedTotalMs`) is
///   compared with the lyrics duration (`lastLineMs - firstLineMs`); a match within 4 s also
///   shifts the lyrics by the intro (the lyrics duration mirrors the provider duration in
///   Muzify, approximated here from the timed lines because the bundle carries no duration).
///
/// Returns the offset in milliseconds; `0` when no shift applies. Plain/unsynced lyrics and
/// non-positive skip ranges are ignored.
int computeLyricsAutoOffsetMs({
  required int trackDurationMs,
  required List<rust.TimeRange> skipRanges,
  List<rust.LyricsLine>? lines,
  required bool synced,
  int? firstLineMs,
  int? lastLineMs,
}) {
  if (!synced || skipRanges.isEmpty) return 0;
  var introEndMs = 0;
  for (final range in skipRanges) {
    final startMs = range.startMs.toInt();
    final endMs = range.endMs.toInt();
    if (startMs >= kLyricsAutoOffsetIntroStartThresholdMs) continue;
    if (endMs <= startMs) continue;
    introEndMs = endMs;
    break;
  }
  if (introEndMs <= 0) return 0;
  // Clamp an over-long intro range to the played track duration.
  if (trackDurationMs > 0 && introEndMs > trackDurationMs) {
    introEndMs = trackDurationMs;
  }
  if (introEndMs <= 0) return 0;
  final first = firstLineMs ?? _firstLyricLineMs(lines);
  if (first != null && first < introEndMs - kLyricsAutoOffsetFirstLineLeadMs) {
    return introEndMs;
  }
  final skippedTotalMs = _skippedTotalMs(skipRanges);
  final last = lastLineMs ?? _lastLyricLineMs(lines);
  if (trackDurationMs <= 0 || skippedTotalMs <= 0) return 0;
  if (first == null || last == null) return 0;
  final lyricsDurationMs = last - first;
  if (lyricsDurationMs <= 0) return 0;
  final shortenedDurationMs = trackDurationMs - skippedTotalMs;
  final delta = (shortenedDurationMs - lyricsDurationMs).abs();
  if (delta < kLyricsAutoOffsetDurationToleranceMs) return introEndMs;
  return 0;
}

/// Timestamp of the first synced line carrying text (mirrors Muzify's `first(where:)`).
int? _firstLyricLineMs(List<rust.LyricsLine>? lines) {
  if (lines == null) return null;
  for (final line in lines) {
    if (line.text.trim().isEmpty) continue;
    return line.timestampMs.toInt();
  }
  return null;
}

/// Timestamp of the last synced line carrying text.
int? _lastLyricLineMs(List<rust.LyricsLine>? lines) {
  if (lines == null) return null;
  for (var i = lines.length - 1; i >= 0; i--) {
    if (lines[i].text.trim().isEmpty) continue;
    return lines[i].timestampMs.toInt();
  }
  return null;
}

/// Sum of all non-empty skip ranges (`max(0, end - start)`).
int _skippedTotalMs(List<rust.TimeRange> ranges) {
  var total = 0;
  for (final range in ranges) {
    final startMs = range.startMs.toInt();
    final endMs = range.endMs.toInt();
    if (endMs > startMs) total += endMs - startMs;
  }
  return total;
}

/// Synced lyric lines currently displayed, or `null` for plain/unsynced lyrics.
List<rust.LyricsLine>? _syncedLyricsFor(PlayerState player) {
  final rich = player.richLyrics;
  if (rich != null && rich.lines.isNotEmpty) {
    if (!rich.isSynced) return null;
    return [
      for (final line in rich.lines)
        rust.LyricsLine(
          timestampMs: BigInt.from(line.startMs),
          text: line.text,
        ),
    ];
  }
  final bundle = player.lyrics;
  if (bundle == null) return null;
  final main = bundle.lyrics?.synced ?? const <rust.LyricsLine>[];
  if (main.isNotEmpty) return main;
  final translation = bundle.translation?.synced ?? const <rust.LyricsLine>[];
  if (translation.isNotEmpty) return translation;
  return null;
}

/// Automatic offset (ms) for the current track, or `0` when the setting is off or the lyrics
/// are not synced.
int _autoLyricsOffsetMs(PlayerState player, AppSettingsState settings) {
  if (!settings.autoLyricsOffset) return 0;
  final lines = _syncedLyricsFor(player);
  if (lines == null) return 0;
  return computeLyricsAutoOffsetMs(
    trackDurationMs: player.audio.duration.inMilliseconds,
    skipRanges: player.skipRanges,
    lines: lines,
    synced: true,
    firstLineMs: _firstLyricLineMs(lines),
    lastLineMs: _lastLyricLineMs(lines),
  );
}

/// Localised lyric-offset label (`+0.5 с` in Russian, `+0.5 s` in English).
String _localizedLyricsOffset(BuildContext context, int offsetMs) {
  return context.trArgs('{0} с', [formatLyricsOffsetValue(offsetMs)]);
}

/// A display row of lyrics: the original line plus optional romanized and paired translation
/// lines. Rows built from rich lyrics also carry the word-level line for karaoke rendering.
class _LyricRow {
  const _LyricRow({
    required this.text,
    this.translation,
    this.timestampMs,
    this.synced = false,
    this.line,
    this.lineIndex,
  });

  final String text;
  final String? translation;
  final int? timestampMs;
  final bool synced;

  /// Rich line data when the row originates from `PlayerState.richLyrics`.
  final RichLyricsLine? line;

  /// Index of [line] inside `PlayerState.richLyrics.lines`.
  final int? lineIndex;
}

String? _aiLine(List<String> aiLines, int index, String text) {
  if (index < 0 || index >= aiLines.length) return null;
  final translated = aiLines[index].trim();
  if (translated.isEmpty || translated == text.trim()) return null;
  return translated;
}

List<_LyricRow> _buildRows(PlayerState player) {
  final rich = player.richLyrics;
  if (rich != null && rich.lines.isNotEmpty) {
    return _buildRichRows(player, rich);
  }
  final bundle = player.lyrics;
  if (bundle == null) return const [];
  final ai = player.aiTranslation;
  final main = bundle.lyrics;
  final translation = bundle.translation;
  final mainSynced = main?.synced ?? const <rust.LyricsLine>[];
  final trSynced = translation?.synced ?? const <rust.LyricsLine>[];

  // Synced original lines, with the translated line paired by timestamp or index.
  if (mainSynced.isNotEmpty) {
    final byTimestamp = <int, String>{};
    for (final line in trSynced) {
      byTimestamp[line.timestampMs.toInt()] = line.text;
    }
    final sameLength = trSynced.length == mainSynced.length;
    return [
      for (var i = 0; i < mainSynced.length; i++)
        _LyricRow(
          text: mainSynced[i].text,
          translation:
              _aiLine(ai, i, mainSynced[i].text) ??
              (trSynced.isEmpty
                  ? null
                  : (byTimestamp[mainSynced[i].timestampMs.toInt()] ??
                        (sameLength ? trSynced[i].text : null))),
          timestampMs: mainSynced[i].timestampMs.toInt(),
          synced: true,
        ),
    ];
  }

  // Only translated synced lines are available.
  if (trSynced.isNotEmpty) {
    return [
      for (var i = 0; i < trSynced.length; i++)
        _LyricRow(
          text: trSynced[i].text,
          translation: _aiLine(ai, i, trSynced[i].text),
          timestampMs: trSynced[i].timestampMs.toInt(),
          synced: true,
        ),
    ];
  }

  // Plain (unsynced) lyrics; translation plain lines are paired by index when present.
  final mainPlain = main?.plain?.trim();
  final trPlain = translation?.plain?.trim();
  final hasMainPlain = mainPlain != null && mainPlain.isNotEmpty;
  final hasTrPlain = trPlain != null && trPlain.isNotEmpty;
  final mainLines = hasMainPlain
      ? mainPlain.split('\n')
      : (hasTrPlain ? trPlain.split('\n') : const <String>[]);
  if (mainLines.isEmpty) return const [];
  final trLines = hasMainPlain && hasTrPlain
      ? trPlain.split('\n')
      : const <String>[];
  return [
    for (var i = 0; i < mainLines.length; i++)
      _LyricRow(
        text: mainLines[i],
        translation:
            _aiLine(ai, i, mainLines[i]) ??
            (i < trLines.length &&
                    trLines[i].trim().isNotEmpty &&
                    trLines[i] != mainLines[i]
                ? trLines[i]
                : null),
      ),
  ];
}

List<_LyricRow> _buildRichRows(PlayerState player, RichLyrics rich) {
  final ai = player.aiTranslation;
  final trSynced =
      player.lyrics?.translation?.synced ?? const <rust.LyricsLine>[];
  final byTimestamp = <int, String>{};
  for (final line in trSynced) {
    byTimestamp[line.timestampMs.toInt()] = line.text;
  }
  final sameLength = trSynced.length == rich.lines.length;
  final synced = rich.isSynced;
  final rows = <_LyricRow>[];
  for (var i = 0; i < rich.lines.length; i++) {
    final line = rich.lines[i];
    final translation =
        _aiLine(ai, i, line.text) ??
        (trSynced.isEmpty
            ? null
            : (byTimestamp[line.startMs] ??
                  (sameLength ? trSynced[i].text : null)));
    rows.add(
      _LyricRow(
        text: line.text,
        translation: translation,
        timestampMs: synced ? line.startMs : null,
        synced: synced,
        line: line,
        lineIndex: i,
      ),
    );
  }
  return rows;
}

/// Original lyric lines (used as the AI translation source, kept 1:1 with the rows).
List<String> _sourceLines(PlayerState player) {
  final rows = _buildRows(player);
  if (rows.isEmpty) return const [];
  final lines = [for (final row in rows) row.text];
  return lines.any((line) => line.trim().isNotEmpty) ? lines : const [];
}

int _activeRowIndex(
  List<_LyricRow> rows,
  Duration position, {
  int offsetMs = 0,
}) {
  if (rows.isEmpty || !rows.any((r) => r.synced && r.timestampMs != null)) {
    return -1;
  }
  final pos = position.inMilliseconds - offsetMs;
  var active = -1;
  for (var i = 0; i < rows.length; i++) {
    final ts = rows[i].timestampMs;
    if (ts == null) continue;
    if (ts <= pos) {
      active = i;
    } else if (rows[i].synced) {
      break;
    }
  }
  return active;
}

/// Synced lyrics panel rendered inside the player (word-level karaoke, bilingual, tap-to-seek,
/// romanization, manual offset and opt-in AI translation).
class PlayerLyricsPanel extends ConsumerStatefulWidget {
  const PlayerLyricsPanel({super.key, this.maxHeight = 220});

  /// Maximum height of the scrollable lines region; the fullscreen view leaves it unbounded.
  final double? maxHeight;

  @override
  ConsumerState<PlayerLyricsPanel> createState() => _PlayerLyricsPanelState();
}

class _PlayerLyricsPanelState extends ConsumerState<PlayerLyricsPanel> {
  void _openFullscreen() {
    showDialog<void>(
      context: context,
      builder: (_) => const _FullscreenLyricsDialog(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = ref.watch(playerControllerProvider);
    final controller = ref.read(playerControllerProvider.notifier);
    if (!player.lyricsVisible) {
      return const SizedBox.shrink();
    }
    return Container(
      key: const ValueKey('player-lyrics-panel'),
      margin: const EdgeInsets.only(top: OmniSpace.md),
      padding: const EdgeInsets.fromLTRB(
        OmniSpace.lg,
        OmniSpace.md,
        OmniSpace.md,
        OmniSpace.md,
      ),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.black.withValues(alpha: 0.36),
            const Color(0xFF0B0F17).withValues(alpha: 0.72),
          ],
        ),
        borderRadius: BorderRadius.circular(OmniRadii.xl),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _LyricsHeader(
            player: player,
            onTranslate: (code) => controller.fetchLyrics(translateTo: code),
            onRefresh: () => controller.fetchLyrics(),
            onFullscreen: _openFullscreen,
          ),
          const SizedBox(height: OmniSpace.sm),
          _LyricsBody(maxHeight: widget.maxHeight, large: false),
        ],
      ),
    );
  }
}

class _LyricsHeader extends ConsumerWidget {
  const _LyricsHeader({
    required this.player,
    required this.onTranslate,
    required this.onRefresh,
    required this.onFullscreen,
    this.onClose,
    this.title,
    this.large = false,
  });

  final PlayerState player;
  final ValueChanged<String> onTranslate;
  final VoidCallback onRefresh;
  final VoidCallback? onFullscreen;
  final VoidCallback? onClose;
  final String? title;
  final bool large;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final resolvedTitle = title ?? context.tr('Текст песни (синхронизация)');
    final settings = ref.watch(appSettingsProvider);
    final hasLyrics =
        player.lyrics != null || (player.richLyrics?.isNotEmpty ?? false);
    final romanized = settings.lyricsRomanized;
    final offsetMs = settings.lyricsOffsetMs;
    final autoOffsetMs = _autoLyricsOffsetMs(player, settings);
    final settingsController = ref.read(appSettingsProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Icon(
              Icons.lyrics_rounded,
              size: large ? 22 : 18,
              color: scheme.primary,
            ),
            const SizedBox(width: OmniSpace.sm),
            Expanded(
              child: Text(
                resolvedTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: large ? 16 : 14,
                  letterSpacing: -0.1,
                  color: Colors.white.withValues(alpha: 0.92),
                ),
              ),
            ),
            if (player.lyrics?.translation != null)
              Container(
                margin: const EdgeInsets.only(right: OmniSpace.xs),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: scheme.secondary.withValues(alpha: 0.20),
                  borderRadius: BorderRadius.circular(OmniRadii.pill),
                  border: Border.all(
                    color: scheme.secondary.withValues(alpha: 0.45),
                  ),
                ),
                child: Text(
                  context.tr('Перевод'),
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ),
            if (hasLyrics)
              PopupMenuButton<String>(
                key: const ValueKey('player-lyrics-translate'),
                tooltip: context.tr('Перевести'),
                enabled: !player.lyricsLoading,
                onSelected: (value) {
                  if (value == 'ai') {
                    unawaited(_openAiTranslateDialog(context, player));
                    return;
                  }
                  onTranslate(value);
                },
                icon: const Icon(Icons.translate_rounded, size: 19),
                color: const Color(0xFF101724),
                itemBuilder: (_) => [
                  for (final entry in _translationLanguages)
                    PopupMenuItem<String>(
                      key: ValueKey('player-lyrics-translate-${entry.$1}'),
                      value: entry.$1,
                      child: Text(entry.$2),
                    ),
                  const PopupMenuDivider(),
                  PopupMenuItem<String>(
                    key: const ValueKey('player-lyrics-translate-ai'),
                    value: 'ai',
                    child: Text(context.tr('AI-перевод…')),
                  ),
                ],
              ),
            IconButton(
              tooltip: context.tr('Обновить текст'),
              key: const ValueKey('player-lyrics-refresh'),
              visualDensity: VisualDensity.compact,
              onPressed: player.lyricsLoading ? null : onRefresh,
              icon: const Icon(Icons.refresh_rounded, size: 19),
            ),
            if (onFullscreen != null && hasLyrics)
              IconButton(
                tooltip: context.tr('На весь экран'),
                key: const ValueKey('player-lyrics-fullscreen'),
                visualDensity: VisualDensity.compact,
                onPressed: onFullscreen,
                icon: const Icon(Icons.fullscreen_rounded, size: 21),
              ),
            if (onClose != null)
              IconButton(
                tooltip: context.tr('Закрыть'),
                key: const ValueKey('player-lyrics-fullscreen-close'),
                visualDensity: VisualDensity.compact,
                onPressed: onClose,
                icon: const Icon(Icons.close_rounded, size: 21),
              ),
          ],
        ),
        Row(
          key: const ValueKey('player-lyrics-controls'),
          children: [
            IconButton(
              key: const ValueKey('player-lyrics-romanize'),
              tooltip: romanized
                  ? context.tr('Романизация включена')
                  : context.tr('Романизация (транслитерация)'),
              visualDensity: VisualDensity.compact,
              iconSize: large ? 20 : 18,
              color: romanized
                  ? scheme.primary
                  : Colors.white.withValues(alpha: 0.78),
              onPressed: hasLyrics
                  ? () => settingsController.setLyricsRomanized(!romanized)
                  : null,
              icon: const Icon(Icons.text_fields_rounded),
            ),
            const Spacer(),
            IconButton(
              key: const ValueKey('player-lyrics-offset-minus'),
              tooltip: context.tr('Текст на 0.5 с раньше'),
              visualDensity: VisualDensity.compact,
              iconSize: large ? 20 : 18,
              onPressed: () => settingsController.setLyricsOffsetMs(
                offsetMs - kLyricsOffsetStepMs,
              ),
              icon: const Icon(Icons.remove_circle_outline_rounded),
            ),
            Text(
              _localizedLyricsOffset(context, offsetMs),
              key: const ValueKey('player-lyrics-offset-value'),
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Colors.white.withValues(alpha: 0.78),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            IconButton(
              key: const ValueKey('player-lyrics-offset-plus'),
              tooltip: context.tr('Текст на 0.5 с позже'),
              visualDensity: VisualDensity.compact,
              iconSize: large ? 20 : 18,
              onPressed: () => settingsController.setLyricsOffsetMs(
                offsetMs + kLyricsOffsetStepMs,
              ),
              icon: const Icon(Icons.add_circle_outline_rounded),
            ),
            if (autoOffsetMs > 0)
              Container(
                margin: const EdgeInsets.only(left: OmniSpace.xs),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(OmniRadii.pill),
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.40),
                  ),
                ),
                child: Text(
                  context.trArgs('Авто {0} (интро)', [
                    _localizedLyricsOffset(context, autoOffsetMs),
                  ]),
                  key: const ValueKey('player-lyrics-auto-offset'),
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _LyricsBody extends ConsumerStatefulWidget {
  const _LyricsBody({required this.maxHeight, required this.large});

  final double? maxHeight;
  final bool large;

  @override
  ConsumerState<_LyricsBody> createState() => _LyricsBodyState();
}

class _LyricsBodyState extends ConsumerState<_LyricsBody> {
  final _scroll = ScrollController();
  final _lineKeys = <int, GlobalKey>{};
  final Map<String, String> _romanizedCache = {};
  String _romanizedTrackKey = '';
  int? _lastHighlighted;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _syncRomanizedCache(String trackKey) {
    if (_romanizedTrackKey == trackKey) return;
    _romanizedTrackKey = trackKey;
    _romanizedCache.clear();
  }

  String? _romanizedFor(CoreBridge bridge, String text) {
    if (text.trim().isEmpty) return null;
    final cached = _romanizedCache[text];
    final String romanized;
    if (cached != null) {
      romanized = cached;
    } else {
      try {
        romanized = bridge.lyricsRomanize(text: text);
      } catch (error) {
        // Romanization is a display nicety; fall back to the original line on failure.
        debugPrint('OmniMusic: lyrics romanize skipped (${error.runtimeType})');
        return null;
      }
      _romanizedCache[text] = romanized;
    }
    return romanized.trim().isEmpty || romanized.trim() == text.trim()
        ? null
        : romanized;
  }

  void _scheduleScrollTo(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final ctx = _lineKeys[index]?.currentContext;
      if (ctx == null) return;
      final box = ctx.findRenderObject();
      if (box is! RenderBox || !box.attached) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) {
        unawaited(
          Scrollable.ensureVisible(
            ctx,
            duration: OmniMotion.normal,
            alignment: 0.4,
          ),
        );
        return;
      }
      final target = viewport.getOffsetToReveal(box, 0.4).offset;
      final position = _scroll.position;
      final clamped = target
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      unawaited(
        _scroll.animateTo(
          clamped,
          duration: OmniMotion.normal,
          curve: OmniMotion.emphasized,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final player = ref.watch(playerControllerProvider);
    final controller = ref.read(playerControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final settings = ref.watch(appSettingsProvider);

    if (player.lyricsLoading) {
      return const Padding(
        padding: EdgeInsets.all(OmniSpace.lg),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }

    final rows = _buildRows(player);
    if (rows.isEmpty) {
      final error = player.lyricsError;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (error != null) ...[
            Text(
              context.tr(error),
              key: const ValueKey('player-lyrics-error'),
              style: TextStyle(
                fontSize: 12.5,
                color: Colors.white.withValues(alpha: 0.86),
              ),
            ),
            const SizedBox(height: OmniSpace.sm),
          ] else ...[
            Text(
              context.tr('Текст песни не найден.'),
              style: TextStyle(
                fontSize: 12.5,
                color: Colors.white.withValues(alpha: 0.60),
              ),
            ),
            const SizedBox(height: OmniSpace.sm),
          ],
          OutlinedButton.icon(
            key: const ValueKey('player-lyrics-find'),
            onPressed: player.lyricsLoading
                ? null
                : () => controller.fetchLyrics(),
            icon: const Icon(Icons.search_rounded, size: 18),
            label: Text(context.tr('Найти текст')),
          ),
        ],
      );
    }

    final rich = player.richLyrics;
    // Effective offset = manual user offset + automatic intro-skip offset. The manual
    // buttons keep editing only the user offset; the auto part is recomputed per track.
    final offsetMs =
        settings.lyricsOffsetMs + _autoLyricsOffsetMs(player, settings);
    final effectiveMs = player.audio.position.inMilliseconds - offsetMs;
    final RichLyrics? activeRich =
        rich != null &&
            rich.isSynced &&
            rows.length == rich.lines.length &&
            rows.first.lineIndex == 0
        ? rich
        : null;
    final activeIndex = activeRich != null
        ? activeRich.highlightLineIndex(effectiveMs)
        : _activeRowIndex(rows, player.audio.position, offsetMs: offsetMs);
    if (activeIndex != _lastHighlighted) {
      _lastHighlighted = activeIndex;
      if (activeIndex >= 0) _scheduleScrollTo(activeIndex);
    }

    final romanizedEnabled = settings.lyricsRomanized;
    final trackKey = player.current?.id ?? '';
    _syncRomanizedCache(trackKey);
    final bridge = ref.read(coreBridgeProvider);

    final list = ListView.builder(
      controller: _scroll,
      shrinkWrap: widget.maxHeight != null,
      padding: const EdgeInsets.symmetric(vertical: OmniSpace.xxs),
      itemCount: rows.length,
      itemBuilder: (context, index) {
        final row = rows[index];
        _lineKeys.putIfAbsent(index, () => GlobalKey());
        final selected = index == activeIndex;
        final canSeek = row.synced && row.timestampMs != null;
        final lineIndex = row.lineIndex;
        final karaoke = selected && lineIndex != null && row.line != null
            ? (activeRich?.wordStates(lineIndex, effectiveMs) ??
                  const <RichWordProgress>[])
            : const <RichWordProgress>[];
        final romanized = romanizedEnabled
            ? _romanizedFor(bridge, row.text)
            : null;
        final seekMs = canSeek
            ? (row.timestampMs! + offsetMs).clamp(0, 1 << 40)
            : 0;
        return _LyricLineTile(
          key: _lineKeys[index],
          index: index,
          row: row,
          selected: selected,
          large: widget.large,
          accent: scheme.primary,
          karaoke: karaoke,
          romanized: romanized,
          onSeek: canSeek
              ? () => controller.seek(Duration(milliseconds: seekMs))
              : null,
        );
      },
    );

    Widget constrained(Widget child) => widget.maxHeight != null
        ? ConstrainedBox(
            constraints: BoxConstraints(maxHeight: widget.maxHeight!),
            child: child,
          )
        : child;

    final error = player.lyricsError;
    if (error == null) return constrained(list);
    final errorText = Text(
      error,
      style: TextStyle(
        fontSize: 11.5,
        color: Colors.white.withValues(alpha: 0.80),
      ),
    );
    if (widget.maxHeight != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          errorText,
          const SizedBox(height: OmniSpace.xxs),
          constrained(list),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        errorText,
        const SizedBox(height: OmniSpace.xxs),
        Expanded(child: list),
      ],
    );
  }
}

class _LyricLineTile extends StatefulWidget {
  const _LyricLineTile({
    super.key,
    required this.index,
    required this.row,
    required this.selected,
    required this.large,
    required this.accent,
    required this.karaoke,
    required this.romanized,
    required this.onSeek,
  });

  final int index;
  final _LyricRow row;
  final bool selected;
  final bool large;
  final Color accent;

  /// Word-level karaoke states; empty for non-active lines and lines without rich data.
  final List<RichWordProgress> karaoke;

  /// Romanized line shown under the original when the romanization toggle is on.
  final String? romanized;
  final VoidCallback? onSeek;

  @override
  State<_LyricLineTile> createState() => _LyricLineTileState();
}

class _LyricLineTileState extends State<_LyricLineTile> {
  bool _hovered = false;

  Widget _karaokeText(TextStyle baseStyle) {
    final passed = widget.accent;
    final upcoming = Colors.white.withValues(alpha: 0.40);
    final spans = <InlineSpan>[];
    for (final word in widget.karaoke) {
      final Color color;
      if (word.passed) {
        color = passed;
      } else if (word.active) {
        color = Color.lerp(upcoming, passed, word.progress) ?? passed;
      } else {
        color = upcoming;
      }
      spans.add(
        TextSpan(
          text: word.text,
          style: TextStyle(color: color),
        ),
      );
    }
    return Text.rich(
      TextSpan(children: spans),
      key: ValueKey('player-lyrics-text-${widget.index}'),
      style: baseStyle,
    );
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final selected = widget.selected;
    final translation = row.translation;
    final romanized = widget.romanized;
    final baseSize = widget.large ? 19.0 : 14.0;
    final selectedSize = widget.large ? 24.0 : 17.5;
    final showSeekIcon = widget.onSeek != null && (selected || _hovered);
    final baseStyle = TextStyle(
      fontSize: selected ? selectedSize : baseSize,
      height: 1.28,
      fontWeight: selected ? FontWeight.w800 : FontWeight.w400,
      letterSpacing: selected ? -0.2 : 0,
      color: selected
          ? Colors.white
          : Colors.white.withValues(alpha: _hovered ? 0.82 : 0.58),
    );
    final textKey = ValueKey('player-lyrics-text-${widget.index}');
    final Widget lineText = widget.karaoke.isEmpty
        ? AnimatedDefaultTextStyle(
            duration: OmniMotion.fast,
            curve: OmniMotion.emphasized,
            style: baseStyle,
            child: Text(row.text, key: textKey),
          )
        : _karaokeText(baseStyle);

    return Semantics(
      button: widget.onSeek != null,
      selected: selected,
      label: row.text,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: InkWell(
          onTap: widget.onSeek,
          borderRadius: BorderRadius.circular(OmniRadii.md),
          child: AnimatedContainer(
            duration: OmniMotion.fast,
            curve: OmniMotion.emphasized,
            padding: EdgeInsets.symmetric(
              vertical: widget.large ? 9 : 5,
              horizontal: widget.large ? 10 : 8,
            ),
            decoration: BoxDecoration(
              color: selected
                  ? widget.accent.withValues(alpha: 0.10)
                  : (_hovered
                        ? Colors.white.withValues(alpha: 0.04)
                        : Colors.transparent),
              borderRadius: BorderRadius.circular(OmniRadii.md),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                AnimatedContainer(
                  duration: OmniMotion.fast,
                  curve: OmniMotion.emphasized,
                  width: selected ? 2.5 : 0,
                  height: widget.large ? 24 : 18,
                  margin: const EdgeInsets.only(right: OmniSpace.sm),
                  decoration: BoxDecoration(
                    color: widget.accent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      lineText,
                      if (romanized != null && romanized.isNotEmpty)
                        Padding(
                          padding: EdgeInsets.only(top: widget.large ? 3 : 1),
                          child: Text(
                            romanized,
                            key: ValueKey(
                              'player-lyrics-romanized-${widget.index}',
                            ),
                            style: TextStyle(
                              fontSize: widget.large ? 14 : 11.5,
                              height: 1.25,
                              fontStyle: FontStyle.italic,
                              fontWeight: FontWeight.w500,
                              color: selected
                                  ? widget.accent.withValues(alpha: 0.92)
                                  : Colors.white.withValues(alpha: 0.42),
                            ),
                          ),
                        ),
                      if (translation != null && translation.isNotEmpty)
                        Padding(
                          padding: EdgeInsets.only(top: widget.large ? 4 : 2),
                          child: Text(
                            translation,
                            key: ValueKey(
                              'player-lyrics-translation-${widget.index}',
                            ),
                            style: TextStyle(
                              fontSize: widget.large ? 15 : 12,
                              height: 1.3,
                              fontWeight: selected
                                  ? FontWeight.w500
                                  : FontWeight.w400,
                              color: selected
                                  ? Colors.white.withValues(alpha: 0.82)
                                  : Colors.white.withValues(alpha: 0.40),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (showSeekIcon)
                  Padding(
                    padding: const EdgeInsets.only(left: OmniSpace.xs),
                    child: Icon(
                      Icons.play_arrow_rounded,
                      size: widget.large ? 22 : 16,
                      color: widget.accent,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FullscreenLyricsDialog extends ConsumerWidget {
  const _FullscreenLyricsDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = ref.watch(playerControllerProvider);
    final controller = ref.read(playerControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final track = player.current;
    final title = track == null
        ? context.tr('Текст песни')
        : (track.artists.isEmpty
              ? track.title
              : '${track.title} — ${track.artists.join(', ')}');
    return Dialog.fullscreen(
      key: const ValueKey('player-lyrics-fullscreen-dialog'),
      backgroundColor: const Color(0xFF0B0F17),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.alphaBlend(
                scheme.primary.withValues(alpha: 0.10),
                const Color(0xFF0B0F17),
              ),
              const Color(0xFF05070C),
            ],
          ),
        ),
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  OmniSpace.lg,
                  OmniSpace.sm,
                  OmniSpace.sm,
                  OmniSpace.xs,
                ),
                child: _LyricsHeader(
                  player: player,
                  title: title,
                  large: true,
                  onTranslate: (code) =>
                      controller.fetchLyrics(translateTo: code),
                  onRefresh: () => controller.fetchLyrics(),
                  onFullscreen: null,
                  onClose: () => Navigator.of(context).pop(),
                ),
              ),
              Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
              const Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: OmniSpace.lg,
                    vertical: OmniSpace.sm,
                  ),
                  child: _LyricsBody(maxHeight: null, large: true),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens the opt-in AI translation dialog for the currently displayed lyric rows.
Future<void> _openAiTranslateDialog(
  BuildContext context,
  PlayerState player,
) async {
  final lines = _sourceLines(player);
  if (lines.isEmpty) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(context.tr('Сначала загрузите текст песни'))),
    );
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (_) => _AiTranslateDialog(lines: lines),
  );
}

class _AiTranslateDialog extends ConsumerStatefulWidget {
  const _AiTranslateDialog({required this.lines});

  final List<String> lines;

  @override
  ConsumerState<_AiTranslateDialog> createState() => _AiTranslateDialogState();
}

class _AiTranslateDialogState extends ConsumerState<_AiTranslateDialog> {
  final _endpoint = TextEditingController(text: defaultAiEndpoint);
  final _model = TextEditingController(text: defaultAiModel);
  final _apiKey = TextEditingController();
  String _targetLang = _translationLanguages.first.$1;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadStoredKey());
  }

  Future<void> _loadStoredKey() async {
    try {
      final stored = await ref
          .read(secretStoreProvider)
          .read(lyricsAiApiKeySecret);
      if (!mounted) return;
      final value = stored?.trim() ?? '';
      if (value.isNotEmpty && _apiKey.text.isEmpty) {
        _apiKey.text = value;
      }
    } catch (error) {
      // Stored key lookup is best-effort; the field can still be filled manually.
      debugPrint('OmniMusic: AI key read skipped (${error.runtimeType})');
    }
  }

  @override
  void dispose() {
    _endpoint.dispose();
    _model.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final endpoint = _endpoint.text.trim();
    final endpointError = validateAiEndpointUrl(endpoint);
    if (endpointError != null) {
      setState(() => _error = context.tr(endpointError));
      return;
    }
    final targetLang = _targetLang.trim();
    if (targetLang.isEmpty) {
      setState(() => _error = context.tr('Выберите язык перевода'));
      return;
    }
    final model = _model.text.trim().isEmpty
        ? defaultAiModel
        : _model.text.trim();
    final apiKey = _apiKey.text.trim();
    setState(() {
      _busy = true;
      _error = null;
    });
    final navigator = Navigator.of(context);
    try {
      final store = ref.read(secretStoreProvider);
      if (apiKey.isEmpty) {
        await store.delete(lyricsAiApiKeySecret);
      } else {
        await store.write(lyricsAiApiKeySecret, apiKey);
      }
      final vpn = ref.read(vpnControllerProvider);
      final socksPort = vpn.isRunning ? vpn.status.proxyPort : null;
      final mode = socksPort == null ? rust.VpnMode.directOnly : vpn.mode;
      final raw = await ref
          .read(coreBridgeProvider)
          .lyricsTranslateAi(
            text: widget.lines.join('\n'),
            targetLang: targetLang,
            endpointUrl: endpoint,
            apiKey: apiKey,
            model: model,
            mode: mode,
            socksPort: socksPort,
          );
      if (!mounted) return;
      final translated = splitAiTranslation(raw);
      if (translated.isEmpty) {
        setState(() {
          _busy = false;
          _error = context.tr('Пустой ответ перевода');
        });
        return;
      }
      ref.read(playerControllerProvider.notifier).setAiTranslation(translated);
      navigator.pop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = context.trArgs('Не удалось перевести: {0}', [error]);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      key: const ValueKey('player-lyrics-ai-dialog'),
      backgroundColor: const Color(0xFF101724),
      title: Text(context.tr('AI-перевод текста')),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                context.tr(
                  'Строки текста отправляются на OpenAI-совместимый эндпоинт. '
                  'Ключ хранится только в защищённом хранилище устройства.',
                ),
                style: TextStyle(
                  fontSize: 12,
                  height: 1.35,
                  color: Colors.white.withValues(alpha: 0.72),
                ),
              ),
              const SizedBox(height: OmniSpace.md),
              TextField(
                key: const ValueKey('player-lyrics-ai-endpoint'),
                controller: _endpoint,
                enabled: !_busy,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: context.tr('URL эндпоинта (https://)'),
                  hintText: defaultAiEndpoint,
                ),
              ),
              const SizedBox(height: OmniSpace.sm),
              TextField(
                key: const ValueKey('player-lyrics-ai-model'),
                controller: _model,
                enabled: !_busy,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: context.tr('Модель'),
                  hintText: defaultAiModel,
                ),
              ),
              const SizedBox(height: OmniSpace.sm),
              TextField(
                key: const ValueKey('player-lyrics-ai-key'),
                controller: _apiKey,
                enabled: !_busy,
                obscureText: true,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: context.tr('API-ключ'),
                ),
              ),
              const SizedBox(height: OmniSpace.sm),
              InputDecorator(
                decoration: InputDecoration(
                  isDense: true,
                  labelText: context.tr('Язык перевода'),
                  border: const OutlineInputBorder(),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    key: const ValueKey('player-lyrics-ai-lang'),
                    isExpanded: true,
                    isDense: true,
                    dropdownColor: const Color(0xFF121A28),
                    value: _targetLang,
                    items: [
                      for (final entry in _translationLanguages)
                        DropdownMenuItem<String>(
                          value: entry.$1,
                          child: Text(entry.$2),
                        ),
                    ],
                    onChanged: _busy
                        ? null
                        : (value) {
                            if (value == null) return;
                            setState(() => _targetLang = value);
                          },
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: OmniSpace.sm),
                Text(
                  context.tr(_error!),
                  key: const ValueKey('player-lyrics-ai-error'),
                  style: TextStyle(fontSize: 12, color: scheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('player-lyrics-ai-cancel'),
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(context.tr('Отмена')),
        ),
        FilledButton(
          key: const ValueKey('player-lyrics-ai-confirm'),
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(context.tr('Перевести')),
        ),
      ],
    );
  }
}
