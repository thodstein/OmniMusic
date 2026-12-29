import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/database/app_database_repo.dart';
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
  final _chapterInput = TextEditingController();
  final _tagPath = TextEditingController();
  final _tagTitle = TextEditingController();
  final _tagArtist = TextEditingController();
  final _tagAlbum = TextEditingController();
  final _tagCover = TextEditingController();
  final _similarArtist = TextEditingController();
  final _similarTitle = TextEditingController();
  String? _exportPlaylistId;

  @override
  void initState() {
    super.initState();
    Future.microtask(
      () => ref.read(toolsControllerProvider.notifier).loadPlaylists(),
    );
  }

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
    _chapterInput.dispose();
    _tagPath.dispose();
    _tagTitle.dispose();
    _tagArtist.dispose();
    _tagAlbum.dispose();
    _tagCover.dispose();
    _similarArtist.dispose();
    _similarTitle.dispose();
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
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              child: ListTile(
                key: const ValueKey('tools-open-podcasts'),
                leading: const Icon(Icons.podcasts_rounded),
                title: const Text('Подкасты и аудиокниги'),
                subtitle: const Text(
                  'iTunes Search, RSS/Atom-ленты и воспроизведение эпизодов',
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => context.push('/podcasts'),
              ),
            ),
            Card(
              child: ListTile(
                key: const ValueKey('tools-open-playlists'),
                leading: const Icon(Icons.queue_music_rounded),
                title: const Text('Плейлисты: порядок, очередь, экспорт'),
                subtitle: const Text(
                  'Создание, reorder/удаление треков, избранное и радио в M3U',
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => context.push('/playlists'),
              ),
            ),
            _Card(
              title: 'Last.fm: похожие треки и «Люблю»',
              subtitle: 'Использует сохранённые API key/secret из настроек; похожие треки можно сразу играть.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey('tools-similar-artist'),
                          controller: _similarArtist,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Исполнитель',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          key: const ValueKey('tools-similar-title'),
                          controller: _similarTitle,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Трек',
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
                      FilledButton(
                        key: const ValueKey('tools-similar-search'),
                        onPressed: state.busy
                            ? null
                            : () => controller.findSimilarTracks(
                                _similarArtist.text,
                                _similarTitle.text,
                              ),
                        child: const Text('Похожие треки'),
                      ),
                      OutlinedButton(
                        key: const ValueKey('tools-love-track'),
                        onPressed: () => controller.loveTrack(
                          _similarArtist.text,
                          _similarTitle.text,
                        ),
                        child: const Text('Люблю (Last.fm)'),
                      ),
                    ],
                  ),
                  for (final track in state.similarTracks)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        track.title,
                        style: const TextStyle(fontSize: 13),
                      ),
                      subtitle: Text(
                        track.artists.join(', '),
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      trailing: const Icon(Icons.play_arrow_rounded, size: 18),
                      onTap: () => ref
                          .read(playerControllerProvider.notifier)
                          .playItem(
                            PlayerQueueItem.fromCatalogTrack(
                              track,
                              context: 'similar',
                            ),
                          ),
                    ),
                ],
              ),
            ),
            _Card(
              title: 'Экспорт плейлистов (M3U8 / JSON / CSV)',
              subtitle:
                  'Сохраняет плейлист в <хранилище>/exports и показывает содержимое; '
                  'потоковые URL не записываются, файл пригоден для обратного импорта.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButton<String>(
                          key: const ValueKey('tools-export-playlist'),
                          isExpanded: true,
                          value:
                              state.playlists.any(
                                (p) => p.id == _exportPlaylistId,
                              )
                              ? _exportPlaylistId
                              : null,
                          hint: const Text('Выберите плейлист'),
                          items: [
                            for (final DbPlaylist playlist in state.playlists)
                              DropdownMenuItem(
                                value: playlist.id,
                                child: Text(
                                  playlist.name,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (value) =>
                              setState(() => _exportPlaylistId = value),
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('tools-export-refresh'),
                        tooltip: 'Обновить список',
                        onPressed: () => ref
                            .read(toolsControllerProvider.notifier)
                            .loadPlaylists(),
                        icon: const Icon(Icons.refresh_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final fmt in const ['m3u8', 'json', 'csv'])
                        OutlinedButton(
                          key: ValueKey('tools-export-$fmt'),
                          onPressed: state.busy || _exportPlaylistId == null
                              ? null
                              : () {
                                  final selected = state.playlists.firstWhere(
                                    (p) => p.id == _exportPlaylistId,
                                  );
                                  controller.exportPlaylist(selected, fmt);
                                },
                          child: Text(fmt.toUpperCase()),
                        ),
                    ],
                  ),
                  if (state.exportedPath != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        state.exportedPath!,
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                  if (state.exportedText != null)
                    Container(
                      margin: const EdgeInsets.only(top: 8),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.black26,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: SelectableText(
                        state.exportedText!,
                        maxLines: 8,
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                ],
              ),
            ),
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
                            : () => controller.resolveDeepLink(
                                _deepLinkInput.text,
                              ),
                        child: const Text('Открыть'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            _Card(
              title: 'Главы трека (track_chapters)',
              subtitle: 'Строки вида «00:00 Intro» / «1:02:15 Solo» сохраняются для текущего трека и используются для навигации.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    key: const ValueKey('tools-chapters-input'),
                    controller: _chapterInput,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: '00:00 Intro\n03:20 Verse\n04:45 Chorus',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      FilledButton(
                        key: const ValueKey('tools-chapters-save'),
                        onPressed: () {
                          final track = player.current?.track;
                          if (track == null) return;
                          controller.saveChapters(track.id, _chapterInput.text);
                        },
                        child: const Text('Сохранить главы'),
                      ),
                      OutlinedButton(
                        key: const ValueKey('tools-chapters-load'),
                        onPressed: () {
                          final track = player.current?.track;
                          if (track == null) return;
                          controller.loadChapters(track.id);
                        },
                        child: Text('Загрузить (${state.chapters.length})'),
                      ),
                    ],
                  ),
                  if (state.chapters.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final c in state.chapters.take(8))
                            Text(
                              '${(c.startMs / 1000).floor() ~/ 60}:${((c.startMs / 1000).floor() % 60).toString().padLeft(2, '0')} · ${c.title}',
                              style: const TextStyle(fontSize: 12),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            _Card(
              title: 'Редактор тегов и обложек (lofty)',
              subtitle: 'Чтение и запись тегов/обложки существующего файла на месте. Cover — JPEG/PNG.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey('tools-tag-path'),
                          controller: _tagPath,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Путь к аудиофайлу',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        key: const ValueKey('tools-tag-pick'),
                        onPressed: () async {
                          final result = await FilePicker.pickFile(
                            type: FileType.audio,
                          );
                          final path = result?.path;
                          if (path != null) _tagPath.text = path;
                        },
                        child: const Text('Выбрать'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      FilledButton(
                        key: const ValueKey('tools-tag-load'),
                        onPressed: state.busy
                            ? null
                            : () async {
                                final path = _tagPath.text.trim();
                                if (path.isEmpty) return;
                                await controller.loadTags(path);
                                final snap = ref
                                    .read(toolsControllerProvider)
                                    .tagSnapshot;
                                if (snap == null) return;
                                _tagTitle.text =
                                    snap['title']?.toString() ?? '';
                                _tagArtist.text =
                                    snap['artist']?.toString() ?? '';
                                _tagAlbum.text =
                                    snap['album']?.toString() ?? '';
                              },
                        child: const Text('Прочитать теги'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey('tools-tag-title'),
                          controller: _tagTitle,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Название',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          key: const ValueKey('tools-tag-artist'),
                          controller: _tagArtist,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Исполнитель',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey('tools-tag-album'),
                          controller: _tagAlbum,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Альбом',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          key: const ValueKey('tools-tag-cover'),
                          controller: _tagCover,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Путь к обложке (JPEG/PNG)',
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
                      FilledButton.icon(
                        key: const ValueKey('tools-tag-save'),
                        onPressed: state.busy
                            ? null
                            : () async {
                                final path = _tagPath.text.trim();
                                if (path.isEmpty) return;
                                final current = ref.read(
                                  toolsControllerProvider,
                                );
                                if (current.tagPath != path ||
                                    current.tagSnapshot == null) {
                                  // Never inherit year/track/ISRC from a different file.
                                  await controller.loadTags(path);
                                  return;
                                }
                                final orig =
                                    current.tagSnapshot ??
                                    const <String, dynamic>{};
                                final tags = <String, dynamic>{
                                  'title': _tagTitle.text.trim(),
                                  'artist': _tagArtist.text.trim(),
                                  'album': _tagAlbum.text.trim(),
                                  if (orig['year'] != null)
                                    'year': orig['year'],
                                  if (orig['track_number'] != null)
                                    'track_number': orig['track_number'],
                                  if (orig['isrc'] != null)
                                    'isrc': orig['isrc'],
                                };
                                await controller.saveTags(
                                  path,
                                  tags,
                                  coverPath: _tagCover.text.trim().isEmpty
                                      ? null
                                      : _tagCover.text.trim(),
                                );
                              },
                        icon: const Icon(Icons.save_rounded, size: 18),
                        label: const Text('Записать теги'),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('tools-open-qr'),
                        onPressed: () => context.push('/qr'),
                        icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                        label: const Text('QR-перенос'),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('tools-open-clips'),
                        onPressed: () => context.push('/clips'),
                        icon: const Icon(Icons.movie_rounded, size: 18),
                        label: const Text('Клипы и PiP'),
                      ),
                    ],
                  ),
                  if (state.tagSnapshot != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: SelectableText(
                        const JsonEncoder.withIndent('  ')
                            .convert(state.tagSnapshot),
                        key: const ValueKey('tools-tag-snapshot'),
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 10.5,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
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
