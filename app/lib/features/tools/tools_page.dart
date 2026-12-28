import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../src/rust/api.dart' as rust;
import '../player/player_controller.dart';
import 'tools_controller.dart';

class ToolsPage extends ConsumerStatefulWidget {
  const ToolsPage({super.key});

  @override
  ConsumerState<ToolsPage> createState() => _ToolsPageState();
}

class _ToolsPageState extends ConsumerState<ToolsPage> {
  final _lyricsQuery = TextEditingController();
  final _lyricsArtist = TextEditingController();
  final _lyricsTitle = TextEditingController();
  final _translate = TextEditingController();
  final _lrcInput = TextEditingController();
  final _chordsQuery = TextEditingController();
  final _chordsInput = TextEditingController();
  final _importInput = TextEditingController();
  final _deepLinkInput = TextEditingController();

  @override
  void dispose() {
    _lyricsQuery.dispose();
    _lyricsArtist.dispose();
    _lyricsTitle.dispose();
    _translate.dispose();
    _lrcInput.dispose();
    _chordsQuery.dispose();
    _chordsInput.dispose();
    _importInput.dispose();
    _deepLinkInput.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(toolsControllerProvider);
    final controller = ref.read(toolsControllerProvider.notifier);
    final player = ref.watch(playerControllerProvider);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Тексты, аккорды и импорт')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (state.error != null)
            _Banner(text: state.error!, color: Colors.redAccent),
          if (state.info != null)
            _Banner(text: state.info!, color: scheme.primary),
          _Card(
            title: 'Текст песни (LRCLIB → NetEase → YTM)',
            subtitle:
                'Синхронный и обычный текст с кэшем в SQLite и переводом.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('tools-lyrics-query'),
                        controller: _lyricsQuery,
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: 'Поиск трека для текста',
                        ),
                        onSubmitted: (_) =>
                            controller.searchLyrics(_lyricsQuery.text),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('tools-lyrics-search'),
                      onPressed: () =>
                          controller.searchLyrics(_lyricsQuery.text),
                      child: const Text('Найти'),
                    ),
                  ],
                ),
                for (final track in state.lyricsResults.take(8))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      track.title,
                      style: const TextStyle(fontSize: 13),
                    ),
                    subtitle: Text(
                      '${track.artists.join(', ')}${track.album == null ? '' : ' · ${track.album}'}',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    trailing: const Icon(Icons.download_rounded, size: 18),
                    onTap: () => controller.fetchLyrics(
                      track,
                      translateTo: _translate.text.trim().isEmpty
                          ? null
                          : _translate.text.trim(),
                    ),
                  ),
                const Divider(height: 20),
                TextField(
                  controller: _lyricsArtist,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Исполнитель',
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('tools-lyrics-title'),
                        controller: _lyricsTitle,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Название трека',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 110,
                      child: TextField(
                        key: const ValueKey('tools-lyrics-translate'),
                        controller: _translate,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Перевод (en)',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    OutlinedButton.icon(
                      key: const ValueKey('tools-lyrics-fetch'),
                      onPressed: state.busy
                          ? null
                          : () {
                              final title = _lyricsTitle.text.trim();
                              if (title.isEmpty) return;
                              controller.fetchLyrics(
                                rust.CanonicalTrack(
                                  id: 'manual:${title.toLowerCase()}',
                                  title: title,
                                  artists: [
                                    if (_lyricsArtist.text.trim().isNotEmpty)
                                      _lyricsArtist.text.trim(),
                                  ],
                                  durationMs: BigInt.zero,
                                  isExplicit: false,
                                  hasCleanVersion: false,
                                  cacheStatus: rust.CacheStatus.metadata,
                                  addedAtMs: 0,
                                  sourceHints: const {},
                                ),
                                translateTo: _translate.text.trim().isEmpty
                                    ? null
                                    : _translate.text.trim(),
                              );
                            },
                      icon: const Icon(Icons.lyrics_rounded, size: 18),
                      label: const Text('Загрузить текст'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('tools-lyrics-current'),
                      onPressed: player.current?.track == null
                          ? null
                          : () => controller.fetchLyrics(
                              player.current!.track!,
                              translateTo: _translate.text.trim().isEmpty
                                  ? null
                                  : _translate.text.trim(),
                            ),
                      icon: const Icon(Icons.music_note_rounded, size: 18),
                      label: const Text('Для текущего трека'),
                    ),
                  ],
                ),
                if (state.lyricsBundle?.lyrics != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Провайдер: ${state.lyricsBundle!.lyrics!.provider}'
                    '${state.lyricsBundle!.lyrics!.language == null ? '' : ' · ${state.lyricsBundle!.lyrics!.language}'}'
                    ' · попыток: ${state.lyricsBundle!.attempts.length}',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    state.lyricsBundle!.lyrics!.synced.isNotEmpty
                        ? state.lyricsBundle!.lyrics!.synced
                              .map((l) => l.text)
                              .join('\n')
                        : state.lyricsBundle!.lyrics!.plain ?? '',
                    style: const TextStyle(fontSize: 13, height: 1.45),
                  ),
                  if (state.lyricsBundle!.translation != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Перевод (${state.lyricsBundle!.translation!.provider})',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    SelectableText(
                      state.lyricsBundle!.translation!.synced.isNotEmpty
                          ? state.lyricsBundle!.translation!.synced
                                .map((l) => l.text)
                                .join('\n')
                          : state.lyricsBundle!.translation!.plain ?? '',
                      style: const TextStyle(fontSize: 12.5, height: 1.4),
                    ),
                  ],
                ],
                const Divider(height: 20),
                TextField(
                  key: const ValueKey('tools-lrc-input'),
                  controller: _lrcInput,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '[00:12.50] Текст строки LRC',
                  ),
                ),
                const SizedBox(height: 6),
                OutlinedButton(
                  key: const ValueKey('tools-lrc-parse'),
                  onPressed: () => controller.parseLrc(_lrcInput.text),
                  child: const Text('Разобрать LRC'),
                ),
                for (final line in state.lyricsText.take(20))
                  Text(
                    '[${line.timestampMs}] ${line.text}',
                    style: const TextStyle(fontSize: 12),
                  ),
              ],
            ),
          ),
          _Card(
            title: 'Аккорды (AmDm + транспонирование)',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('tools-chords-query'),
                        controller: _chordsQuery,
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: 'Исполнитель — название',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('tools-chords-fetch'),
                      onPressed: state.busy
                          ? null
                          : () => controller.fetchChords(_chordsQuery.text),
                      child: const Text('Найти'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    OutlinedButton(
                      key: const ValueKey('tools-chords-down'),
                      onPressed: state.chordSheet == null
                          ? null
                          : () => controller.transposeChords(-1),
                      child: const Text('−1'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      key: const ValueKey('tools-chords-up'),
                      onPressed: state.chordSheet == null
                          ? null
                          : () => controller.transposeChords(1),
                      child: const Text('+1'),
                    ),
                    const SizedBox(width: 8),
                    if (state.chordSheet != null)
                      Text(
                        '${state.chordSheet!.title} — ${state.chordSheet!.artist}'
                        '${state.chordSheet!.originalKey == null ? '' : ' (${state.chordSheet!.originalKey})'}',
                        style: const TextStyle(fontSize: 12),
                      ),
                  ],
                ),
                if (state.chordSheet != null) ...[
                  const SizedBox(height: 8),
                  SelectableText(
                    state.chordSheet!.content,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                      height: 1.4,
                    ),
                  ),
                ],
                const Divider(height: 20),
                TextField(
                  key: const ValueKey('tools-chords-input'),
                  controller: _chordsInput,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'Am F C G\nТекст песни',
                  ),
                ),
                const SizedBox(height: 6),
                OutlinedButton(
                  key: const ValueKey('tools-chords-parse'),
                  onPressed: () => controller.parseChords(_chordsInput.text),
                  child: const Text('Разобрать аккорды'),
                ),
              ],
            ),
          ),
          _Card(
            title: 'Импорт плейлистов и deep links',
            subtitle: 'Текст, CSV, M3U, JSON, YouTube/Deezer/Spotify/Apple/SoundCloud/Bandcamp/Яндекс.Музыка ссылки. Секреты не нужны.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('tools-import-input'),
                  controller: _importInput,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText:
                        'Artist - Title\nhttps://music.yandex.ru/album/...',
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    OutlinedButton(
                      key: const ValueKey('tools-import-parse'),
                      onPressed: () =>
                          controller.parseImport(_importInput.text),
                      child: const Text('Разобрать'),
                    ),
                    FilledButton(
                      key: const ValueKey('tools-import-match'),
                      onPressed: state.busy || state.importParsed == null
                          ? null
                          : () => controller.matchImport(),
                      child: const Text('Сопоставить'),
                    ),
                  ],
                ),
                if (state.importParsed != null)
                  Text(
                    'Источник: ${state.importParsed!.source} · записей: ${state.importParsed!.entries.length}'
                    '${state.importParsed!.playlistName == null ? '' : ' · ${state.importParsed!.playlistName}'}',
                    style: const TextStyle(fontSize: 12),
                  ),
                if (state.importReport != null) ...[
                  Text(
                    'Сопоставлено: ${state.importReport!.matched} / ${state.importReport!.total}',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  for (final item in state.importReport!.items.take(15))
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '${item.entry.artist} — ${item.entry.title}',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                      subtitle: Text(
                        item.matched == null
                            ? 'Не найден (score ${item.score})'
                            : '${item.matched!.title} · ${item.matched!.artists.join(', ')} (score ${item.score})',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                ],
                const Divider(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('tools-deeplink-input'),
                        controller: _deepLinkInput,
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: 'https://music.yandex.ru/album/...',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('tools-deeplink-resolve'),
                      onPressed: state.busy
                          ? null
                          : () =>
                                controller.resolveDeepLink(_deepLinkInput.text),
                      child: const Text('Открыть'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.title, this.subtitle, required this.child});

  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: const Color(0xFF0B0F17),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 4),
                Text(
                  subtitle!,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.35,
                    color: Colors.white.withValues(alpha: 0.55),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(text, style: const TextStyle(fontSize: 12)),
    );
  }
}
