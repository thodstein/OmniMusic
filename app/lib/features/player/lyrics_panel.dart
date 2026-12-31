import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
  const PlayerLyricsPanel({super.key});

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
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF0B0F17),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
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
          const SizedBox(height: 8),
          const _LyricsBody(maxHeight: 220, large: false),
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
    final hasLyrics = player.lyrics != null;
    return Row(
      children: [
        Icon(Icons.lyrics_rounded, size: large ? 22 : 18),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: large ? 16 : 14,
            ),
          ),
        ),
        if (player.lyrics?.translation != null)
          const Padding(
            padding: EdgeInsets.only(right: 6),
            child: Chip(label: Text('Перевод')),
          ),
        if (hasLyrics)
          PopupMenuButton<String>(
            key: const ValueKey('player-lyrics-translate'),
            tooltip: 'Перевести',
            enabled: !player.lyricsLoading,
            onSelected: onTranslate,
            itemBuilder: (_) => [
              for (final entry in _translationLanguages)
                PopupMenuItem<String>(
                  key: ValueKey('player-lyrics-translate-${entry.$1}'),
                  value: entry.$1,
                  child: Text(entry.$2),
                ),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: const [
                  Icon(Icons.translate_rounded, size: 18),
                  SizedBox(width: 4),
                  Text('Перевести', style: TextStyle(fontSize: 12.5)),
                ],
              ),
            ),
          ),
        IconButton(
          tooltip: 'Обновить текст',
          key: const ValueKey('player-lyrics-refresh'),
          onPressed: player.lyricsLoading ? null : onRefresh,
          icon: const Icon(Icons.refresh_rounded, size: 18),
        ),
        if (onFullscreen != null && hasLyrics)
          IconButton(
            tooltip: 'На весь экран',
            key: const ValueKey('player-lyrics-fullscreen'),
            onPressed: onFullscreen,
            icon: const Icon(Icons.fullscreen_rounded, size: 20),
          ),
        if (onClose != null)
          IconButton(
            tooltip: 'Закрыть',
            key: const ValueKey('player-lyrics-fullscreen-close'),
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded, size: 20),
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
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 200),
          alignment: 0.4,
        );
        return;
      }
      final target = viewport.getOffsetToReveal(box, 0.4).offset;
      final position = _scroll.position;
      final clamped = target
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      _scroll.animateTo(
        clamped,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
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
        padding: EdgeInsets.all(16),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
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
              style: const TextStyle(fontSize: 12.5, color: Colors.white70),
            ),
            const SizedBox(height: 8),
          ] else ...[
            Text(
              'Текст песни не найден.',
              style: TextStyle(
                fontSize: 12.5,
                color: Colors.white.withValues(alpha: 0.55),
              ),
            ),
            const SizedBox(height: 8),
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
      padding: EdgeInsets.zero,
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
      style: const TextStyle(fontSize: 11.5, color: Colors.white70),
    );
    if (widget.maxHeight != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [errorText, const SizedBox(height: 4), constrained(list)],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        errorText,
        const SizedBox(height: 4),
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
    final baseSize = widget.large ? 18.0 : 13.5;
    final selectedSize = widget.large ? 23.0 : 16.0;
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
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: EdgeInsets.symmetric(
              vertical: widget.large ? 8 : 4,
              horizontal: 4,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        row.text,
                        style: TextStyle(
                          fontSize: selected ? selectedSize : baseSize,
                          fontWeight: selected
                              ? FontWeight.w800
                              : FontWeight.w400,
                          color: selected
                              ? widget.accent
                              : Colors.white.withValues(alpha: 0.62),
                        ),
                      ),
                      if (translation != null && translation.isNotEmpty)
                        Padding(
                          padding: EdgeInsets.only(top: widget.large ? 3 : 2),
                          child: Text(
                            translation,
                            style: TextStyle(
                              fontSize: widget.large ? 15 : 11.5,
                              fontWeight: FontWeight.w400,
                              color: Colors.white.withValues(
                                alpha: selected ? 0.78 : 0.42,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (showSeekIcon)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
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
    final track = player.current;
    final title = track == null
        ? 'Текст песни'
        : (track.artists.isEmpty
              ? track.title
              : '${track.title} — ${track.artists.join(', ')}');
    return Dialog.fullscreen(
      key: const ValueKey('player-lyrics-fullscreen-dialog'),
      backgroundColor: const Color(0xFF0B0F17),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 6, 4),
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
            const Divider(height: 1),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: const _LyricsBody(maxHeight: null, large: true),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
