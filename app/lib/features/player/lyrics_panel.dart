import 'dart:async';

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/omni_tokens.dart';
import '../../src/rust/api.dart' as rust;
import 'player_controller.dart';

const _translationLanguages = <(String, String)>[
  ('ru', 'Русский'),
  ('en', 'English'),
  ('de', 'Deutsch'),
  ('es', 'Español'),
  ('fr', 'Français'),
];

/// A display row of lyrics: the original line plus an optional paired translation line.
class _LyricRow {
  const _LyricRow({
    required this.text,
    this.translation,
    this.timestampMs,
    this.synced = false,
  });

  final String text;
  final String? translation;
  final int? timestampMs;
  final bool synced;
}

List<_LyricRow> _buildRows(PlayerState player) {
  final bundle = player.lyrics;
  if (bundle == null) return const [];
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
          translation: trSynced.isEmpty
              ? null
              : (byTimestamp[mainSynced[i].timestampMs.toInt()] ??
                    (sameLength ? trSynced[i].text : null)),
          timestampMs: mainSynced[i].timestampMs.toInt(),
          synced: true,
        ),
    ];
  }

  // Only translated synced lines are available.
  if (trSynced.isNotEmpty) {
    return [
      for (final line in trSynced)
        _LyricRow(
          text: line.text,
          timestampMs: line.timestampMs.toInt(),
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
            i < trLines.length &&
                trLines[i].trim().isNotEmpty &&
                trLines[i] != mainLines[i]
            ? trLines[i]
            : null,
      ),
  ];
}

int _activeRowIndex(List<_LyricRow> rows, Duration position) {
  if (rows.isEmpty || !rows.any((r) => r.synced && r.timestampMs != null)) {
    return -1;
  }
  final pos = position.inMilliseconds;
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

/// Synced lyrics panel rendered inside the player (bilingual, tap-to-seek, fullscreen).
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

class _LyricsHeader extends StatelessWidget {
  const _LyricsHeader({
    required this.player,
    required this.onTranslate,
    required this.onRefresh,
    required this.onFullscreen,
    this.onClose,
    this.title = 'Текст песни (синхронизация)',
    this.large = false,
  });

  final PlayerState player;
  final ValueChanged<String> onTranslate;
  final VoidCallback onRefresh;
  final VoidCallback? onFullscreen;
  final VoidCallback? onClose;
  final String title;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasLyrics = player.lyrics != null;
    return Row(
      children: [
        Icon(
          Icons.lyrics_rounded,
          size: large ? 22 : 18,
          color: scheme.primary,
        ),
        const SizedBox(width: OmniSpace.sm),
        Expanded(
          child: Text(
            title,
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
            child: const Text(
              'Перевод',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ),
        if (hasLyrics)
          PopupMenuButton<String>(
            key: const ValueKey('player-lyrics-translate'),
            tooltip: 'Перевести',
            enabled: !player.lyricsLoading,
            onSelected: onTranslate,
            icon: const Icon(Icons.translate_rounded, size: 19),
            color: const Color(0xFF101724),
            itemBuilder: (_) => [
              for (final entry in _translationLanguages)
                PopupMenuItem<String>(
                  key: ValueKey('player-lyrics-translate-${entry.$1}'),
                  value: entry.$1,
                  child: Text(entry.$2),
                ),
            ],
          ),
        IconButton(
          tooltip: 'Обновить текст',
          key: const ValueKey('player-lyrics-refresh'),
          visualDensity: VisualDensity.compact,
          onPressed: player.lyricsLoading ? null : onRefresh,
          icon: const Icon(Icons.refresh_rounded, size: 19),
        ),
        if (onFullscreen != null && hasLyrics)
          IconButton(
            tooltip: 'На весь экран',
            key: const ValueKey('player-lyrics-fullscreen'),
            visualDensity: VisualDensity.compact,
            onPressed: onFullscreen,
            icon: const Icon(Icons.fullscreen_rounded, size: 21),
          ),
        if (onClose != null)
          IconButton(
            tooltip: 'Закрыть',
            key: const ValueKey('player-lyrics-fullscreen-close'),
            visualDensity: VisualDensity.compact,
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded, size: 21),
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
  int? _lastHighlighted;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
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
              error,
              key: const ValueKey('player-lyrics-error'),
              style: TextStyle(
                fontSize: 12.5,
                color: Colors.white.withValues(alpha: 0.86),
              ),
            ),
            const SizedBox(height: OmniSpace.sm),
          ] else ...[
            Text(
              'Текст песни не найден.',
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
            label: const Text('Найти текст'),
          ),
        ],
      );
    }

    final activeIndex = _activeRowIndex(rows, player.audio.position);
    if (activeIndex != _lastHighlighted) {
      _lastHighlighted = activeIndex;
      if (activeIndex >= 0) _scheduleScrollTo(activeIndex);
    }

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
        return _LyricLineTile(
          key: _lineKeys[index],
          row: row,
          selected: selected,
          large: widget.large,
          accent: scheme.primary,
          onSeek: canSeek
              ? () => controller.seek(Duration(milliseconds: row.timestampMs!))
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
    required this.row,
    required this.selected,
    required this.large,
    required this.accent,
    required this.onSeek,
  });

  final _LyricRow row;
  final bool selected;
  final bool large;
  final Color accent;
  final VoidCallback? onSeek;

  @override
  State<_LyricLineTile> createState() => _LyricLineTileState();
}

class _LyricLineTileState extends State<_LyricLineTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final selected = widget.selected;
    final translation = row.translation;
    final baseSize = widget.large ? 19.0 : 14.0;
    final selectedSize = widget.large ? 24.0 : 17.5;
    final showSeekIcon = widget.onSeek != null && (selected || _hovered);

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
                      AnimatedDefaultTextStyle(
                        duration: OmniMotion.fast,
                        curve: OmniMotion.emphasized,
                        style: TextStyle(
                          fontSize: selected ? selectedSize : baseSize,
                          height: 1.28,
                          fontWeight: selected
                              ? FontWeight.w800
                              : FontWeight.w400,
                          letterSpacing: selected ? -0.2 : 0,
                          color: selected
                              ? Colors.white
                              : Colors.white.withValues(
                                  alpha: _hovered ? 0.82 : 0.58,
                                ),
                        ),
                        child: Text(row.text),
                      ),
                      if (translation != null && translation.isNotEmpty)
                        Padding(
                          padding: EdgeInsets.only(top: widget.large ? 4 : 2),
                          child: Text(
                            translation,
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
        ? 'Текст песни'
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
