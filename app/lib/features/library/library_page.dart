import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../widgets/media_tile.dart';
import '../player/player_controller.dart';
import 'local_library_controller.dart';

class LibraryPage extends ConsumerWidget {
  const LibraryPage({super.key});

  Future<void> _pickFolder(BuildContext context, WidgetRef ref) async {
    final picker = ref.read(directoryPickerProvider);
    final path = await picker();
    if (path == null || path.isEmpty) return;
    await ref.read(localLibraryProvider.notifier).scanFolder(path);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(localLibraryProvider);
    final player = ref.watch(playerControllerProvider);
    final tracks = library.tracks;

    return CustomScrollView(
      key: const PageStorageKey('library-scroll'),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Локальная медиатека',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${tracks.length} трек(ов) · FLAC, WAV, MP3, M4A, Opus/OGG и .cue-образы',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.55),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                FilledButton.icon(
                  key: const ValueKey('library-pick-folder'),
                  onPressed: library.scanning
                      ? null
                      : () => _pickFolder(context, ref),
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
        if (library.error != null)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            sliver: SliverToBoxAdapter(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.redAccent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  library.error!,
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            ),
          ),
        if (library.issues.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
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
        if (tracks.isEmpty && !library.scanning)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
            sliver: SliverToBoxAdapter(
              child: Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: const Color(0xFF0B0F17),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Text(
                  'Пока пусто. Нажмите «Добавить папку» и выберите локальный каталог. Сканер читает теги через lofty, '
                  'разбирает .cue-листы и показывает виртуальные треки с точными таймкодами.',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.66),
                    height: 1.4,
                  ),
                ),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            sliver: SliverList.builder(
              itemCount: tracks.length,
              itemBuilder: (context, index) {
                final track = tracks[index];
                final item = PlayerQueueItem.fromLocalTrack(track);
                final badges = <String>[
                  if (track.codec != null) track.codec!.name.toUpperCase(),
                  if (track.cue != null) 'CUE ${track.cue!.trackNumber}',
                  if (track.bitrateKbps != null) '${track.bitrateKbps} kbps',
                ];
                return MediaTile(
                  key: ValueKey('library-track-${track.id}'),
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
    );
  }
}
