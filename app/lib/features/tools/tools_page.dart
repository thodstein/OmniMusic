import 'dart:convert';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/database/app_database_repo.dart';
import '../../core/omni_tokens.dart';
import '../../src/rust/api.dart' as rust;
import '../player/player_controller.dart';
import 'tools_controller.dart';

const double _maxContentWidth = 1100;

InputDecoration _fieldDecoration(
  BuildContext context, {
  required String label,
  String? hint,
  Widget? prefixIcon,
}) {
  final scheme = Theme.of(context).colorScheme;
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final idle = OutlineInputBorder(
    borderRadius: BorderRadius.circular(OmniRadii.md),
    borderSide: BorderSide(
      color: isDark
          ? Colors.white.withValues(alpha: 0.10)
          : scheme.outlineVariant.withValues(alpha: 0.6),
    ),
  );
  return InputDecoration(
    isDense: true,
    labelText: label,
    hintText: hint,
    prefixIcon: prefixIcon,
    filled: true,
    fillColor: isDark
        ? Colors.white.withValues(alpha: 0.04)
        : scheme.surfaceContainerLow,
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    border: idle,
    enabledBorder: idle,
    focusedBorder: idle.copyWith(
      borderSide: BorderSide(
        color: scheme.primary.withValues(alpha: 0.65),
        width: 1.4,
      ),
    ),
  );
}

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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(-0.8, -1.0),
                    radius: 1.15,
                    colors: [
                      scheme.primary.withValues(alpha: isDark ? 0.15 : 0.09),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final side = math.max(
                OmniSpace.lg,
                (constraints.maxWidth - _maxContentWidth) / 2,
              );
              return SingleChildScrollView(
                key: const PageStorageKey('tools-scroll'),
                padding: EdgeInsets.fromLTRB(
                  side,
                  OmniSpace.sm,
                  side,
                  OmniSpace.xxxl,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _PageHero(
                      icon: Icons.auto_awesome_rounded,
                      title: 'Тексты, аккорды и импорт',
                      subtitle: 'Тексты песен, аккорды, импорт плейлистов, главы, теги и QR',
                      chips: [
                        _HeroStatChip(
                          icon: Icons.queue_music_rounded,
                          label: 'Плейлистов: ${state.playlists.length}',
                        ),
                        if (player.current != null)
                          const _HeroStatChip(
                            icon: Icons.music_note_rounded,
                            label: 'Трек выбран',
                          ),
                        if (state.busy)
                          const _HeroStatChip(
                            icon: Icons.hourglass_top_rounded,
                            label: 'Выполняется…',
                          ),
                      ],
                    ),
                    if (state.error != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      _Banner(
                        text: state.error!,
                        color: scheme.error,
                        icon: Icons.error_outline_rounded,
                      ),
                    ],
                    if (state.info != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      _Banner(
                        text: state.info!,
                        color: scheme.primary,
                        icon: Icons.check_circle_outline_rounded,
                      ),
                    ],
                    const SizedBox(height: OmniSpace.lg),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final cards = [
                          _QuickNavCard(
                            key: const ValueKey('tools-open-podcasts'),
                            icon: Icons.podcasts_rounded,
                            title: 'Подкасты и аудиокниги',
                            subtitle: 'iTunes Search, RSS/Atom-ленты и воспроизведение эпизодов',
                            onTap: () => context.push('/podcasts'),
                          ),
                          _QuickNavCard(
                            key: const ValueKey('tools-open-playlists'),
                            icon: Icons.queue_music_rounded,
                            title: 'Плейлисты: порядок, очередь, экспорт',
                            subtitle: 'Создание, reorder/удаление треков, избранное и радио в M3U',
                            onTap: () => context.push('/playlists'),
                          ),
                        ];
                        if (constraints.maxWidth < 620) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              cards[0],
                              const SizedBox(height: OmniSpace.md),
                              cards[1],
                            ],
                          );
                        }
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: cards[0]),
                            const SizedBox(width: OmniSpace.md),
                            Expanded(child: cards[1]),
                          ],
                        );
                      },
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.favorite_rounded,
                      title: 'Last.fm: похожие треки и «Люблю»',
                      subtitle: 'Использует сохранённые API key/secret из настроек; похожие треки можно сразу играть.',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _FieldGrid(
                            minItemWidth: 220,
                            children: [
                              TextField(
                                key: const ValueKey('tools-similar-artist'),
                                controller: _similarArtist,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Исполнитель',
                                ),
                              ),
                              TextField(
                                key: const ValueKey('tools-similar-title'),
                                controller: _similarTitle,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Трек',
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: OmniSpace.md),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              _PrimaryButton(
                                key: const ValueKey('tools-similar-search'),
                                onPressed: state.busy
                                    ? null
                                    : () => controller.findSimilarTracks(
                                        _similarArtist.text,
                                        _similarTitle.text,
                                      ),
                                icon: Icons.auto_awesome_rounded,
                                label: 'Похожие треки',
                              ),
                              _GhostButton(
                                key: const ValueKey('tools-love-track'),
                                onPressed: () => controller.loveTrack(
                                  _similarArtist.text,
                                  _similarTitle.text,
                                ),
                                icon: Icons.favorite_border_rounded,
                                label: 'Люблю (Last.fm)',
                              ),
                            ],
                          ),
                          if (state.similarTracks.isNotEmpty) ...[
                            const SizedBox(height: OmniSpace.md),
                            for (final track in state.similarTracks)
                              _ResultRow(
                                title: track.title,
                                subtitle: track.artists.join(', '),
                                trailingIcon: Icons.play_arrow_rounded,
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
                        ],
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.file_download_outlined,
                      title: 'Экспорт плейлистов (M3U8 / JSON / CSV)',
                      subtitle:
                          'Сохраняет плейлист в <хранилище>/exports и показывает содержимое; '
                          'потоковые URL не записываются, файл пригоден для обратного импорта.',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: OmniSpace.md,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? Colors.white.withValues(alpha: 0.04)
                                        : scheme.surfaceContainerLow,
                                    borderRadius: BorderRadius.circular(
                                      OmniRadii.md,
                                    ),
                                    border: Border.all(
                                      color: isDark
                                          ? Colors.white.withValues(alpha: 0.10)
                                          : scheme.outlineVariant.withValues(
                                              alpha: 0.6,
                                            ),
                                    ),
                                  ),
                                  child: DropdownButton<String>(
                                    key: const ValueKey(
                                      'tools-export-playlist',
                                    ),
                                    isExpanded: true,
                                    underline: const SizedBox.shrink(),
                                    dropdownColor: isDark
                                        ? const Color(0xFF121826)
                                        : scheme.surfaceContainerHigh,
                                    value:
                                        state.playlists.any(
                                          (p) => p.id == _exportPlaylistId,
                                        )
                                        ? _exportPlaylistId
                                        : null,
                                    hint: const Text('Выберите плейлист'),
                                    items: [
                                      for (final DbPlaylist playlist
                                          in state.playlists)
                                        DropdownMenuItem(
                                          value: playlist.id,
                                          child: Text(
                                            playlist.name,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                    ],
                                    onChanged: (value) => setState(
                                      () => _exportPlaylistId = value,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: OmniSpace.xs),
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
                          const SizedBox(height: OmniSpace.md),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              for (final fmt in const ['m3u8', 'json', 'csv'])
                                _GhostButton(
                                  key: ValueKey('tools-export-$fmt'),
                                  onPressed:
                                      state.busy || _exportPlaylistId == null
                                      ? null
                                      : () {
                                          final selected = state.playlists
                                              .firstWhere(
                                                (p) =>
                                                    p.id == _exportPlaylistId,
                                              );
                                          controller.exportPlaylist(
                                            selected,
                                            fmt,
                                          );
                                        },
                                  icon: switch (fmt) {
                                    'json' => Icons.data_object_rounded,
                                    'csv' => Icons.table_chart_rounded,
                                    _ => Icons.playlist_play_rounded,
                                  },
                                  label: fmt.toUpperCase(),
                                ),
                            ],
                          ),
                          if (state.exportedPath != null) ...[
                            const SizedBox(height: OmniSpace.md),
                            _InsetPanel(
                              icon: Icons.save_alt_rounded,
                              child: SelectableText(
                                state.exportedPath!,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                          if (state.exportedText != null) ...[
                            const SizedBox(height: OmniSpace.sm),
                            _CodePanel(
                              child: SelectableText(
                                state.exportedText!,
                                maxLines: 8,
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontFamily: 'monospace',
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.lyrics_rounded,
                      title: 'Текст песни (LRCLIB → NetEase → YTM)',
                      subtitle: 'Синхронный и обычный текст с кэшем в SQLite и переводом.',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final field = TextField(
                                key: const ValueKey('tools-lyrics-query'),
                                controller: _lyricsQuery,
                                decoration: _fieldDecoration(
                                  context,
                                  hint: 'Поиск трека для текста',
                                  label: 'Поиск трека для текста',
                                  prefixIcon: const Icon(
                                    Icons.search_rounded,
                                    size: 20,
                                  ),
                                ),
                                onSubmitted: (_) =>
                                    controller.searchLyrics(_lyricsQuery.text),
                              );
                              final button = _PrimaryButton(
                                key: const ValueKey('tools-lyrics-search'),
                                onPressed: () =>
                                    controller.searchLyrics(_lyricsQuery.text),
                                icon: Icons.search_rounded,
                                label: 'Найти',
                              );
                              if (constraints.maxWidth < 480) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    field,
                                    const SizedBox(height: OmniSpace.sm),
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: button,
                                    ),
                                  ],
                                );
                              }
                              return Row(
                                children: [
                                  Expanded(child: field),
                                  const SizedBox(width: OmniSpace.sm),
                                  button,
                                ],
                              );
                            },
                          ),
                          if (state.lyricsResults.isNotEmpty) ...[
                            const SizedBox(height: OmniSpace.sm),
                            for (final track in state.lyricsResults.take(8))
                              _ResultRow(
                                title: track.title,
                                subtitle:
                                    '${track.artists.join(', ')}${track.album == null ? '' : ' · ${track.album}'}',
                                trailingIcon: Icons.download_rounded,
                                onTap: () => controller.fetchLyrics(
                                  track,
                                  translateTo: _translate.text.trim().isEmpty
                                      ? null
                                      : _translate.text.trim(),
                                ),
                              ),
                          ],
                          const SizedBox(height: OmniSpace.md),
                          Divider(
                            height: 1,
                            color: foreground.withValues(alpha: 0.08),
                          ),
                          const SizedBox(height: OmniSpace.md),
                          _FieldGrid(
                            minItemWidth: 220,
                            children: [
                              TextField(
                                controller: _lyricsArtist,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Исполнитель',
                                ),
                              ),
                              TextField(
                                key: const ValueKey('tools-lyrics-title'),
                                controller: _lyricsTitle,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Название трека',
                                ),
                              ),
                              TextField(
                                key: const ValueKey('tools-lyrics-translate'),
                                controller: _translate,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Перевод (en)',
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: OmniSpace.md),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              _GhostButton(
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
                                              if (_lyricsArtist.text
                                                  .trim()
                                                  .isNotEmpty)
                                                _lyricsArtist.text.trim(),
                                            ],
                                            durationMs: BigInt.zero,
                                            isExplicit: false,
                                            hasCleanVersion: false,
                                            cacheStatus:
                                                rust.CacheStatus.metadata,
                                            addedAtMs: 0,
                                            sourceHints: const {},
                                          ),
                                          translateTo:
                                              _translate.text.trim().isEmpty
                                              ? null
                                              : _translate.text.trim(),
                                        );
                                      },
                                icon: Icons.lyrics_rounded,
                                label: 'Загрузить текст',
                              ),
                              _GhostButton(
                                key: const ValueKey('tools-lyrics-current'),
                                onPressed: player.current?.track == null
                                    ? null
                                    : () => controller.fetchLyrics(
                                        player.current!.track!,
                                        translateTo:
                                            _translate.text.trim().isEmpty
                                            ? null
                                            : _translate.text.trim(),
                                      ),
                                icon: Icons.music_note_rounded,
                                label: 'Для текущего трека',
                              ),
                            ],
                          ),
                          if (state.lyricsBundle?.lyrics != null) ...[
                            const SizedBox(height: OmniSpace.md),
                            _InsetPanel(
                              icon: Icons.notes_rounded,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Провайдер: ${state.lyricsBundle!.lyrics!.provider}'
                                    '${state.lyricsBundle!.lyrics!.language == null ? '' : ' · ${state.lyricsBundle!.lyrics!.language}'}'
                                    ' · попыток: ${state.lyricsBundle!.attempts.length}',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(height: OmniSpace.sm),
                                  SelectableText(
                                    state
                                            .lyricsBundle!
                                            .lyrics!
                                            .synced
                                            .isNotEmpty
                                        ? state.lyricsBundle!.lyrics!.synced
                                              .map((l) => l.text)
                                              .join('\n')
                                        : state.lyricsBundle!.lyrics!.plain ??
                                              '',
                                    style: const TextStyle(
                                      fontSize: 13,
                                      height: 1.45,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          if (state.lyricsBundle?.translation != null) ...[
                            const SizedBox(height: OmniSpace.sm),
                            _InsetPanel(
                              icon: Icons.translate_rounded,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Перевод (${state.lyricsBundle!.translation!.provider})',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                  const SizedBox(height: OmniSpace.xs),
                                  SelectableText(
                                    state
                                            .lyricsBundle!
                                            .translation!
                                            .synced
                                            .isNotEmpty
                                        ? state
                                              .lyricsBundle!
                                              .translation!
                                              .synced
                                              .map((l) => l.text)
                                              .join('\n')
                                        : state
                                                  .lyricsBundle!
                                                  .translation!
                                                  .plain ??
                                              '',
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      height: 1.4,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(height: OmniSpace.md),
                          Divider(
                            height: 1,
                            color: foreground.withValues(alpha: 0.08),
                          ),
                          const SizedBox(height: OmniSpace.md),
                          TextField(
                            key: const ValueKey('tools-lrc-input'),
                            controller: _lrcInput,
                            maxLines: 3,
                            decoration: _fieldDecoration(
                              context,
                              label: 'LRC',
                              hint: '[00:12.50] Текст строки LRC',
                            ),
                          ),
                          const SizedBox(height: OmniSpace.md),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: _GhostButton(
                              key: const ValueKey('tools-lrc-parse'),
                              onPressed: () =>
                                  controller.parseLrc(_lrcInput.text),
                              icon: Icons.subtitles_rounded,
                              label: 'Разобрать LRC',
                            ),
                          ),
                          if (state.lyricsText.isNotEmpty) ...[
                            const SizedBox(height: OmniSpace.md),
                            for (final line in state.lyricsText.take(20))
                              Padding(
                                padding: const EdgeInsets.only(
                                  bottom: OmniSpace.xxs,
                                ),
                                child: Text(
                                  '[${line.timestampMs}] ${line.text}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.piano_rounded,
                      title: 'Аккорды (AmDm + транспонирование)',
                      subtitle: 'Поиск аккордов и сдвиг тональности на полтона',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final field = TextField(
                                key: const ValueKey('tools-chords-query'),
                                controller: _chordsQuery,
                                decoration: _fieldDecoration(
                                  context,
                                  hint: 'Исполнитель — название',
                                  label: 'Исполнитель — название',
                                ),
                              );
                              final button = _PrimaryButton(
                                key: const ValueKey('tools-chords-fetch'),
                                onPressed: state.busy
                                    ? null
                                    : () => controller.fetchChords(
                                        _chordsQuery.text,
                                      ),
                                icon: Icons.search_rounded,
                                label: 'Найти',
                              );
                              if (constraints.maxWidth < 480) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    field,
                                    const SizedBox(height: OmniSpace.sm),
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: button,
                                    ),
                                  ],
                                );
                              }
                              return Row(
                                children: [
                                  Expanded(child: field),
                                  const SizedBox(width: OmniSpace.sm),
                                  button,
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: OmniSpace.md),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              _GhostButton(
                                key: const ValueKey('tools-chords-down'),
                                onPressed: state.chordSheet == null
                                    ? null
                                    : () => controller.transposeChords(-1),
                                icon: Icons.remove_rounded,
                                label: '−1',
                              ),
                              _GhostButton(
                                key: const ValueKey('tools-chords-up'),
                                onPressed: state.chordSheet == null
                                    ? null
                                    : () => controller.transposeChords(1),
                                icon: Icons.add_rounded,
                                label: '+1',
                              ),
                              if (state.chordSheet != null)
                                Text(
                                  '${state.chordSheet!.title} — ${state.chordSheet!.artist}'
                                  '${state.chordSheet!.originalKey == null ? '' : ' (${state.chordSheet!.originalKey})'}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                          if (state.chordSheet != null) ...[
                            const SizedBox(height: OmniSpace.md),
                            _CodePanel(
                              child: SelectableText(
                                state.chordSheet!.content,
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 12,
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(height: OmniSpace.md),
                          Divider(
                            height: 1,
                            color: foreground.withValues(alpha: 0.08),
                          ),
                          const SizedBox(height: OmniSpace.md),
                          TextField(
                            key: const ValueKey('tools-chords-input'),
                            controller: _chordsInput,
                            maxLines: 3,
                            decoration: _fieldDecoration(
                              context,
                              label: 'Аккорды и текст',
                              hint: 'Am F C G\nТекст песни',
                            ),
                          ),
                          const SizedBox(height: OmniSpace.md),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: _GhostButton(
                              key: const ValueKey('tools-chords-parse'),
                              onPressed: () =>
                                  controller.parseChords(_chordsInput.text),
                              icon: Icons.piano_rounded,
                              label: 'Разобрать аккорды',
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.playlist_add_rounded,
                      title: 'Импорт плейлистов и deep links',
                      subtitle: 'Текст, CSV, M3U, JSON, YouTube/Deezer/Spotify/Apple/SoundCloud/Bandcamp/Яндекс.Музыка ссылки. Секреты не нужны.',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            key: const ValueKey('tools-import-input'),
                            controller: _importInput,
                            maxLines: 4,
                            decoration: _fieldDecoration(
                              context,
                              label: 'Список треков или ссылка',
                              hint: 'Artist - Title\nhttps://music.yandex.ru/album/...',
                            ),
                          ),
                          const SizedBox(height: OmniSpace.md),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              _GhostButton(
                                key: const ValueKey('tools-import-parse'),
                                onPressed: () =>
                                    controller.parseImport(_importInput.text),
                                icon: Icons.rule_rounded,
                                label: 'Разобрать',
                              ),
                              _PrimaryButton(
                                key: const ValueKey('tools-import-match'),
                                onPressed:
                                    state.busy || state.importParsed == null
                                    ? null
                                    : () => controller.matchImport(),
                                icon: Icons.link_rounded,
                                label: 'Сопоставить',
                              ),
                            ],
                          ),
                          if (state.importParsed != null) ...[
                            const SizedBox(height: OmniSpace.md),
                            _InsetPanel(
                              icon: Icons.info_outline_rounded,
                              child: Text(
                                'Источник: ${state.importParsed!.source} · записей: ${state.importParsed!.entries.length}'
                                '${state.importParsed!.playlistName == null ? '' : ' · ${state.importParsed!.playlistName}'}',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          ],
                          if (state.importReport != null) ...[
                            const SizedBox(height: OmniSpace.md),
                            Text(
                              'Сопоставлено: ${state.importReport!.matched} / ${state.importReport!.total}',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: foreground,
                              ),
                            ),
                            const SizedBox(height: OmniSpace.xs),
                            for (final item in state.importReport!.items.take(
                              15,
                            ))
                              _ResultRow(
                                title:
                                    '${item.entry.artist} — ${item.entry.title}',
                                subtitle: item.matched == null
                                    ? 'Не найден (score ${item.score})'
                                    : '${item.matched!.title} · ${item.matched!.artists.join(', ')} (score ${item.score})',
                                trailingIcon: item.matched == null
                                    ? Icons.search_off_rounded
                                    : Icons.check_circle_outline_rounded,
                                tint: item.matched == null
                                    ? scheme.onSurfaceVariant
                                    : scheme.primary,
                              ),
                          ],
                          const SizedBox(height: OmniSpace.md),
                          Divider(
                            height: 1,
                            color: foreground.withValues(alpha: 0.08),
                          ),
                          const SizedBox(height: OmniSpace.md),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final field = TextField(
                                key: const ValueKey('tools-deeplink-input'),
                                controller: _deepLinkInput,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Deep link',
                                  hint: 'https://music.yandex.ru/album/...',
                                ),
                              );
                              final button = _PrimaryButton(
                                key: const ValueKey('tools-deeplink-resolve'),
                                onPressed: state.busy
                                    ? null
                                    : () => controller.resolveDeepLink(
                                        _deepLinkInput.text,
                                      ),
                                icon: Icons.open_in_new_rounded,
                                label: 'Открыть',
                              );
                              if (constraints.maxWidth < 480) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    field,
                                    const SizedBox(height: OmniSpace.sm),
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: button,
                                    ),
                                  ],
                                );
                              }
                              return Row(
                                children: [
                                  Expanded(child: field),
                                  const SizedBox(width: OmniSpace.sm),
                                  button,
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.format_list_numbered_rounded,
                      title: 'Главы трека (track_chapters)',
                      subtitle: 'Строки вида «00:00 Intro» / «1:02:15 Solo» сохраняются для текущего трека и используются для навигации.',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            key: const ValueKey('tools-chapters-input'),
                            controller: _chapterInput,
                            maxLines: 4,
                            decoration: _fieldDecoration(
                              context,
                              label: 'Главы',
                              hint: '00:00 Intro\n03:20 Verse\n04:45 Chorus',
                            ),
                          ),
                          const SizedBox(height: OmniSpace.md),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              _PrimaryButton(
                                key: const ValueKey('tools-chapters-save'),
                                onPressed: () {
                                  final track = player.current?.track;
                                  if (track == null) return;
                                  controller.saveChapters(
                                    track.id,
                                    _chapterInput.text,
                                  );
                                },
                                icon: Icons.save_rounded,
                                label: 'Сохранить главы',
                              ),
                              _GhostButton(
                                key: const ValueKey('tools-chapters-load'),
                                onPressed: () {
                                  final track = player.current?.track;
                                  if (track == null) return;
                                  controller.loadChapters(track.id);
                                },
                                icon: Icons.download_rounded,
                                label: 'Загрузить (${state.chapters.length})',
                              ),
                            ],
                          ),
                          if (state.chapters.isNotEmpty) ...[
                            const SizedBox(height: OmniSpace.md),
                            for (final c in state.chapters.take(8))
                              Padding(
                                padding: const EdgeInsets.only(
                                  bottom: OmniSpace.xs,
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: scheme.primary.withValues(
                                          alpha: 0.14,
                                        ),
                                        borderRadius: BorderRadius.circular(
                                          OmniRadii.xs,
                                        ),
                                      ),
                                      child: Text(
                                        '${(c.startMs / 1000).floor() ~/ 60}:${((c.startMs / 1000).floor() % 60).toString().padLeft(2, '0')}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: scheme.primary,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: OmniSpace.sm),
                                    Expanded(
                                      child: Text(
                                        c.title,
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.edit_note_rounded,
                      title: 'Редактор тегов и обложек (lofty)',
                      subtitle: 'Чтение и запись тегов/обложки существующего файла на месте. Cover — JPEG/PNG.',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final field = TextField(
                                key: const ValueKey('tools-tag-path'),
                                controller: _tagPath,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Путь к аудиофайлу',
                                ),
                              );
                              final pick = _GhostButton(
                                key: const ValueKey('tools-tag-pick'),
                                onPressed: () async {
                                  final result = await FilePicker.pickFile(
                                    type: FileType.audio,
                                  );
                                  final path = result?.path;
                                  if (path != null) _tagPath.text = path;
                                },
                                icon: Icons.folder_open_rounded,
                                label: 'Выбрать',
                              );
                              if (constraints.maxWidth < 480) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    field,
                                    const SizedBox(height: OmniSpace.sm),
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: pick,
                                    ),
                                  ],
                                );
                              }
                              return Row(
                                children: [
                                  Expanded(child: field),
                                  const SizedBox(width: OmniSpace.sm),
                                  pick,
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: OmniSpace.md),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              _PrimaryButton(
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
                                icon: Icons.document_scanner_rounded,
                                label: 'Прочитать теги',
                              ),
                            ],
                          ),
                          const SizedBox(height: OmniSpace.md),
                          _FieldGrid(
                            minItemWidth: 220,
                            children: [
                              TextField(
                                key: const ValueKey('tools-tag-title'),
                                controller: _tagTitle,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Название',
                                ),
                              ),
                              TextField(
                                key: const ValueKey('tools-tag-artist'),
                                controller: _tagArtist,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Исполнитель',
                                ),
                              ),
                              TextField(
                                key: const ValueKey('tools-tag-album'),
                                controller: _tagAlbum,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Альбом',
                                ),
                              ),
                              TextField(
                                key: const ValueKey('tools-tag-cover'),
                                controller: _tagCover,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Путь к обложке (JPEG/PNG)',
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: OmniSpace.md),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              _PrimaryButton(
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
                                            'track_number':
                                                orig['track_number'],
                                          if (orig['isrc'] != null)
                                            'isrc': orig['isrc'],
                                        };
                                        await controller.saveTags(
                                          path,
                                          tags,
                                          coverPath:
                                              _tagCover.text.trim().isEmpty
                                              ? null
                                              : _tagCover.text.trim(),
                                        );
                                      },
                                icon: Icons.save_rounded,
                                label: 'Записать теги',
                              ),
                              _GhostButton(
                                key: const ValueKey('tools-open-qr'),
                                onPressed: () => context.push('/qr'),
                                icon: Icons.qr_code_2_rounded,
                                label: 'QR-перенос',
                              ),
                              _GhostButton(
                                key: const ValueKey('tools-open-clips'),
                                onPressed: () => context.push('/clips'),
                                icon: Icons.movie_rounded,
                                label: 'Клипы и PiP',
                              ),
                            ],
                          ),
                          if (state.tagSnapshot != null) ...[
                            const SizedBox(height: OmniSpace.md),
                            _CodePanel(
                              child: SelectableText(
                                const JsonEncoder.withIndent('  ')
                                    .convert(state.tagSnapshot),
                                key: const ValueKey('tools-tag-snapshot'),
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 10.5,
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _QuickNavCard extends StatelessWidget {
  const _QuickNavCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    final radius = BorderRadius.circular(24);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(OmniSpace.lg),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.white.withValues(alpha: 0.06)
                : scheme.surfaceContainerHigh.withValues(alpha: 0.72),
            borderRadius: radius,
            border: Border.all(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.08)
                  : Colors.black.withValues(alpha: 0.06),
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(OmniRadii.md),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      scheme.primary,
                      Color.lerp(scheme.primary, scheme.secondary, 0.75)!,
                    ],
                  ),
                ),
                child: Icon(icon, size: 22, color: scheme.onPrimary),
              ),
              const SizedBox(width: OmniSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.1,
                        color: foreground,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: OmniSpace.sm),
              Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}

class _ResultRow extends StatelessWidget {
  const _ResultRow({
    required this.title,
    required this.subtitle,
    required this.trailingIcon,
    this.onTap,
    this.tint,
  });

  final String title;
  final String subtitle;
  final IconData trailingIcon;
  final VoidCallback? onTap;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final radius = BorderRadius.circular(OmniRadii.md);
    return Padding(
      padding: const EdgeInsets.only(bottom: OmniSpace.xs),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: OmniSpace.sm,
              vertical: OmniSpace.xs,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: isDark ? Colors.white : scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.3,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: OmniSpace.sm),
                Icon(
                  trailingIcon,
                  size: 18,
                  color: tint ?? scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PageHero extends StatelessWidget {
  const _PageHero({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.chips = const [],
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final List<Widget> chips;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.primary,
              isDark ? 0.42 : 0.28,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              const Color(0xFF1D2B4D),
              isDark ? 0.50 : 0.18,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.secondary,
              isDark ? 0.30 : 0.20,
            )!,
          ],
        ),
        border: Border.all(color: foreground.withValues(alpha: 0.12)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            right: -22,
            top: -34,
            child: IgnorePointer(
              child: Container(
                width: 140,
                height: 140,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.06),
                ),
              ),
            ),
          ),
          Positioned(
            right: 18,
            bottom: -12,
            child: IgnorePointer(
              child: Icon(
                icon,
                size: 104,
                color: Colors.white.withValues(alpha: 0.09),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(OmniSpace.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withValues(
                          alpha: isDark ? 0.14 : 0.42,
                        ),
                      ),
                      child: Icon(icon, size: 20, color: foreground),
                    ),
                    const SizedBox(width: OmniSpace.md),
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.5,
                          height: 1.15,
                          color: foreground,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: OmniSpace.xs),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 13,
                    color: foreground.withValues(alpha: 0.78),
                  ),
                ),
                if (chips.isNotEmpty) ...[
                  const SizedBox(height: OmniSpace.sm),
                  Wrap(
                    spacing: OmniSpace.xs,
                    runSpacing: OmniSpace.xs,
                    children: chips,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroStatChip extends StatelessWidget {
  const _HeroStatChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: isDark ? 0.10 : 0.42),
        borderRadius: OmniRadii.pillAll,
        border: Border.all(color: foreground.withValues(alpha: 0.14)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: foreground.withValues(alpha: 0.85)),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              height: 1.2,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }
}

class _GlassCard extends StatelessWidget {
  const _GlassCard({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.child,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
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
                child: Icon(icon, size: 19, color: scheme.primary),
              ),
              const SizedBox(width: OmniSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.1,
                        color: foreground,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        subtitle!,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.lg),
          child,
        ],
      ),
    );
  }
}

class _InsetPanel extends StatelessWidget {
  const _InsetPanel({required this.icon, required this.child});

  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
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
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 17, color: scheme.primary),
          const SizedBox(width: OmniSpace.sm),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class _CodePanel extends StatelessWidget {
  const _CodePanel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.black.withValues(alpha: 0.35)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(OmniRadii.md),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : Colors.black.withValues(alpha: 0.05),
        ),
      ),
      child: SizedBox(width: double.infinity, child: child),
    );
  }
}

class _FieldGrid extends StatelessWidget {
  const _FieldGrid({required this.children, this.minItemWidth = 220});

  final List<Widget> children;
  final double minItemWidth;

  @override
  Widget build(BuildContext context) {
    const spacing = OmniSpace.sm;
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final columns = (maxWidth / minItemWidth).floor().clamp(1, 3);
        final width = (maxWidth - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final child in children)
              SizedBox(width: math.max(0, width - 0.01), child: child),
          ],
        );
      },
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final radius = OmniRadii.pillAll;
    return Opacity(
      opacity: enabled ? 1 : 0.42,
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
          boxShadow: enabled
              ? [
                  BoxShadow(
                    color: scheme.primary.withValues(alpha: 0.30),
                    blurRadius: 18,
                    spreadRadius: -4,
                    offset: const Offset(0, 8),
                  ),
                ]
              : null,
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: radius,
            onTap: onPressed,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 18, color: scheme.onPrimary),
                    const SizedBox(width: OmniSpace.sm),
                  ],
                  Text(
                    label,
                    style: TextStyle(
                      color: scheme.onPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GhostButton extends StatelessWidget {
  const _GhostButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: foreground,
        disabledForegroundColor: foreground.withValues(alpha: 0.38),
        backgroundColor: isDark
            ? Colors.white.withValues(alpha: 0.05)
            : scheme.surfaceContainerHigh.withValues(alpha: 0.7),
        side: BorderSide(color: foreground.withValues(alpha: 0.16)),
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        minimumSize: const Size(0, 44),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18),
            const SizedBox(width: OmniSpace.sm),
          ],
          Text(label),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, required this.color, required this.icon});

  final String text;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: OmniSpace.sm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
