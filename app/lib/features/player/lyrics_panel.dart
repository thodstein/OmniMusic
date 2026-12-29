import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../src/rust/api.dart' as rust;
import 'player_controller.dart';

/// Synced lyrics panel rendered inside the player (karaoke-style line highlighting).
class PlayerLyricsPanel extends ConsumerStatefulWidget {
  const PlayerLyricsPanel({super.key});

  @override
  ConsumerState<PlayerLyricsPanel> createState() => _PlayerLyricsPanelState();
}

class _PlayerLyricsPanelState extends ConsumerState<PlayerLyricsPanel> {
  final _scroll = ScrollController();
  final _lineKeys = <int, GlobalKey>{};
  int? _lastHighlighted;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  List<rust.LyricsLine> _lines(PlayerState player) {
    final bundle = player.lyrics;
    if (bundle == null) return const [];
    final translation = bundle.translation?.synced;
    if (translation != null && translation.isNotEmpty) return translation;
    final lyrics = bundle.lyrics;
    if (lyrics == null) return const [];
    if (lyrics.synced.isNotEmpty) return lyrics.synced;
    if (lyrics.plain == null || lyrics.plain!.isEmpty) return const [];
    return [
      for (final line in lyrics.plain!.split('\n'))
        rust.LyricsLine(timestampMs: BigInt.zero, text: line),
    ];
  }

  void _scrollToActive(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _lineKeys[index]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 180),
          alignment: 0.4,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final player = ref.watch(playerControllerProvider);
    final controller = ref.read(playerControllerProvider.notifier);
    final lines = _lines(player);
    final active = controller.currentLyricLine(player.audio.position);
    final activeIndex = active == null ? -1 : lines.indexOf(active);
    if (activeIndex != _lastHighlighted && activeIndex >= 0) {
      _lastHighlighted = activeIndex;
      _scrollToActive(activeIndex);
    }
    final scheme = Theme.of(context).colorScheme;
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
          Row(
            children: [
              const Icon(Icons.lyrics_rounded, size: 18),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Текст песни (синхронизация)',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              if (player.lyrics?.translation != null)
                const Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: Chip(label: Text('Перевод')),
                ),
              IconButton(
                tooltip: 'Перевести на русский',
                key: const ValueKey('player-lyrics-translate'),
                onPressed: player.lyricsLoading
                    ? null
                    : () => controller.fetchLyrics(translateTo: 'ru'),
                icon: const Icon(Icons.translate_rounded, size: 18),
              ),
              IconButton(
                tooltip: 'Обновить текст',
                key: const ValueKey('player-lyrics-refresh'),
                onPressed: player.lyricsLoading
                    ? null
                    : () => controller.fetchLyrics(),
                icon: const Icon(Icons.refresh_rounded, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (player.lyricsLoading)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (player.lyricsError != null)
            Text(
              player.lyricsError!,
              style: const TextStyle(fontSize: 12.5, color: Colors.white70),
            )
          else if (lines.isEmpty)
            Text(
              'Текст не найден. Нажмите «Обновить» или добавьте перевод.',
              style: TextStyle(
                fontSize: 12.5,
                color: Colors.white.withValues(alpha: 0.55),
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: ListView.builder(
                controller: _scroll,
                shrinkWrap: true,
                itemCount: lines.length,
                itemBuilder: (context, index) {
                  final line = lines[index];
                  final selected = index == activeIndex;
                  _lineKeys.putIfAbsent(index, () => GlobalKey());
                  return Padding(
                    key: _lineKeys[index],
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Text(
                      line.text,
                      style: TextStyle(
                        fontSize: selected ? 16 : 13.5,
                        fontWeight: selected
                            ? FontWeight.w800
                            : FontWeight.w400,
                        color: selected
                            ? scheme.primary
                            : Colors.white.withValues(alpha: 0.62),
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
