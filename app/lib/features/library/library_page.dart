import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../../widgets/media_tile.dart';
import '../../widgets/omni_artwork.dart';
import '../player/player_controller.dart';
import 'local_library_controller.dart';

class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key});

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  final TextEditingController _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _pickFolder() async {
    final picker = ref.read(directoryPickerProvider);
    final path = await picker();
    if (path == null || path.isEmpty) return;
    await ref.read(localLibraryProvider.notifier).scanFolder(path);
  }

  List<PlayerQueueItem> _items(List<rust.CanonicalTrack> tracks) {
    return [for (final track in tracks) PlayerQueueItem.fromLocalTrack(track)];
  }

  Future<void> _playAll(
    List<PlayerQueueItem> items, {
    bool shuffle = false,
  }) async {
    if (items.isEmpty) return;
    final list = [...items];
    if (shuffle) list.shuffle(math.Random());
    await ref.read(playerControllerProvider.notifier).playQueue(list);
  }

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(localLibraryProvider);
    final player = ref.watch(playerControllerProvider);
    final scheme = Theme.of(context).colorScheme;
    final allTracks = library.tracks;
    final needle = _query.trim().toLowerCase();
    final tracks = needle.isEmpty
        ? allTracks
        : allTracks.where((t) {
            final hay = '${t.title} ${t.artists.join(' ')} ${t.album ?? ''}'
                .toLowerCase();
            return hay.contains(needle);
          }).toList();
    final albums = <String>{
      for (final t in allTracks)
        if ((t.album ?? '').trim().isNotEmpty)
          '${t.album}|${t.artists.isNotEmpty ? t.artists.first : ''}',
    }.length;
    final hours = allTracks.fold<int>(
      0,
      (sum, t) => sum + t.durationMs.toInt(),
    );

    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-0.7, -1.2),
                  radius: 1.1,
                  colors: [
                    scheme.primary.withValues(alpha: 0.13),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
        ),
        CustomScrollView(
          key: const PageStorageKey('library-scroll'),
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(24, 20, 20, 8),
              sliver: SliverToBoxAdapter(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Локальная медиатека',
                            style: Theme.of(context).textTheme.headlineSmall
                                ?.copyWith(fontWeight: FontWeight.w800),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${allTracks.length} треков · $albums альбомов · '
                            '${(hours / 3600000).toStringAsFixed(1)} ч',
                            style: TextStyle(
                              color: scheme.onSurfaceVariant,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    FilledButton.icon(
                      key: const ValueKey('library-pick-folder'),
                      onPressed: library.scanning ? null : _pickFolder,
                      icon: library.scanning
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.folder_open_rounded),
                      label: Text(
                        library.scanning ? 'Сканирование…' : 'Добавить папку',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (allTracks.isNotEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 8, 20, 6),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        key: const ValueKey('library-search-field'),
                        controller: _search,
                        onChanged: (value) => setState(() => _query = value),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: 'Найти в медиатеке',
                          prefixIcon: const Icon(Icons.search_rounded),
                          suffixIcon: _query.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: 'Очистить',
                                  icon: const Icon(Icons.close_rounded),
                                  onPressed: () {
                                    _search.clear();
                                    setState(() => _query = '');
                                  },
                                ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          FilledButton.tonalIcon(
                            key: const ValueKey('library-play-all'),
                            onPressed: () => _playAll(_items(allTracks)),
                            icon: const Icon(Icons.play_arrow_rounded),
                            label: const Text('Слушать все'),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            key: const ValueKey('library-shuffle'),
                            onPressed: () =>
                                _playAll(_items(allTracks), shuffle: true),
                            icon: const Icon(Icons.shuffle_rounded),
                            label: const Text('Перемешать'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            if (library.error != null)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 6, 20, 6),
                sliver: SliverToBoxAdapter(
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: scheme.errorContainer.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: scheme.error.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Text(
                      library.error!,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: scheme.onErrorContainer,
                      ),
                    ),
                  ),
                ),
              ),
            if (library.issues.isNotEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 4, 20, 6),
                sliver: SliverToBoxAdapter(
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: Text(
                      'Предупреждения сканирования: ${library.issues.length}',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    children: [
                      for (final issue in library.issues.take(20))
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(
                            Icons.warning_amber_rounded,
                            size: 18,
                          ),
                          title: Text(
                            issue.message,
                            style: const TextStyle(fontSize: 12),
                          ),
                          subtitle: Text(
                            issue.path,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            if (allTracks.isEmpty && !library.scanning)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 20, 20, 24),
                sliver: SliverToBoxAdapter(
                  child: Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(color: scheme.outlineVariant),
                    ),
                    child: Row(
                      children: [
                        OmniArtwork.placeholder(
                          context,
                          size: 64,
                          radius: 18,
                          icon: Icons.library_music_rounded,
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'В медиатеке пока пусто',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurface,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Нажмите «Добавить папку» и выберите локальный каталог. '
                                'Поддержаны FLAC, WAV, MP3, M4A, Opus/OGG и .cue-образы.',
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                  fontSize: 12.5,
                                  height: 1.4,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else if (tracks.isEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 16, 20, 24),
                sliver: SliverToBoxAdapter(
                  child: Text(
                    _query.trim().isEmpty
                        ? 'Ничего не найдено'
                        : 'По запросу «${_query.trim()}» ничего нет',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 2, 16, 24),
                sliver: SliverList.builder(
                  itemCount: tracks.length,
                  itemBuilder: (context, index) {
                    final track = tracks[index];
                    final item = PlayerQueueItem.fromLocalTrack(track);
                    final cover =
                        track.coverUrl ??
                        (track.localCoverPath != null &&
                                track.localCoverPath!.isNotEmpty
                            ? Uri.file(track.localCoverPath!).toString()
                            : null);
                    final badges = <String>[
                      if (track.codec != null) track.codec!.name.toUpperCase(),
                      if (track.cue != null) 'CUE ${track.cue!.trackNumber}',
                      if (track.bitrateKbps != null)
                        '${track.bitrateKbps} kbps',
                    ];
                    return MediaTile(
                      key: ValueKey('library-track-${track.id}'),
                      coverUrl: cover,
                      title: track.title,
                      subtitle: [
                        if (track.artists.isNotEmpty)
                          track.artists.join(', ')
                        else
                          'Неизвестный исполнитель',
                        if (track.album != null) track.album!,
                      ].join(' · '),
                      badges: badges,
                      trailingText: formatDuration(
                        Duration(milliseconds: track.durationMs.toInt()),
                      ),
                      highlighted: player.current?.id == track.id,
                      onTap: () => ref
                          .read(playerControllerProvider.notifier)
                          .playItem(item),
                    );
                  },
                ),
              ),
          ],
        ),
      ],
    );
  }
}
