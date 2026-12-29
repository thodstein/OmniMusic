import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../src/rust/api.dart' as rust;
import 'playlists_controller.dart';

class PlaylistsPage extends ConsumerStatefulWidget {
  const PlaylistsPage({super.key});

  @override
  ConsumerState<PlaylistsPage> createState() => _PlaylistsPageState();
}

class _PlaylistsPageState extends ConsumerState<PlaylistsPage> {
  final _name = TextEditingController();

  @override
  void initState() {
    super.initState();
    Future.microtask(
      () => ref.read(playlistsControllerProvider.notifier).load(),
    );
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(playlistsControllerProvider);
    final controller = ref.read(playlistsControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final selected = state.selected;
    return Scaffold(
      appBar: AppBar(title: const Text('Плейлисты')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (state.error != null)
            _Banner(text: state.error!, color: Colors.redAccent),
          if (state.info != null)
            _Banner(text: state.info!, color: scheme.primary),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    key: const ValueKey('playlists-name'),
                    controller: _name,
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: 'Название нового плейлиста',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      FilledButton(
                        key: const ValueKey('playlists-create'),
                        onPressed: state.busy
                            ? null
                            : () async {
                                final id = await controller.createPlaylist(
                                  _name.text,
                                );
                                if (id != null) _name.clear();
                              },
                        child: const Text('Создать плейлист'),
                      ),
                      OutlinedButton(
                        key: const ValueKey('playlists-save-queue'),
                        onPressed: state.busy
                            ? null
                            : () => controller.saveQueueAsPlaylist(_name.text),
                        child: const Text('Сохранить очередь как плейлист'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      OutlinedButton(
                        key: const ValueKey('playlists-export-favorites'),
                        onPressed: state.busy
                            ? null
                            : controller.exportFavorites,
                        child: const Text('Экспорт избранного (M3U)'),
                      ),
                      OutlinedButton(
                        key: const ValueKey('playlists-export-radio'),
                        onPressed: state.busy
                            ? null
                            : controller.exportRadioStations,
                        child: const Text('Экспорт радиостанций (M3U)'),
                      ),
                    ],
                  ),
                  if (state.exportedPath != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: SelectableText(
                        state.exportedPath!,
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (state.playlists.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 30),
              child: Center(child: Text('Плейлистов пока нет')),
            ),
          for (final playlist in state.playlists)
            Card(
              key: ValueKey('playlists-item-${playlist.id}'),
              child: ListTile(
                leading: Icon(
                  playlist.isSmart
                      ? Icons.auto_awesome_rounded
                      : Icons.queue_music_rounded,
                ),
                title: Text(playlist.name),
                subtitle: Text(
                  '${playlist.isSmart ? 'Smart Playlist' : 'Плейлист'}'
                  '${playlist.description == null || playlist.description!.isEmpty ? '' : ' · ${playlist.description}'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                selected: selected?.id == playlist.id,
                onTap: () => controller.openPlaylist(playlist),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      key: ValueKey('playlists-open-${playlist.id}'),
                      tooltip: 'Открыть',
                      onPressed: () => controller.openPlaylist(playlist),
                      icon: const Icon(Icons.open_in_new_rounded),
                    ),
                    IconButton(
                      key: ValueKey('playlists-delete-${playlist.id}'),
                      tooltip: 'Удалить плейлист',
                      onPressed: () => controller.deletePlaylist(playlist.id),
                      icon: const Icon(Icons.delete_outline_rounded),
                    ),
                  ],
                ),
              ),
            ),
          if (selected != null) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Text(
                    selected.name,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                FilledButton.icon(
                  key: const ValueKey('playlist-play'),
                  onPressed: state.tracks.isEmpty
                      ? null
                      : controller.playSelected,
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('Играть'),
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
                    key: ValueKey('playlist-export-$fmt'),
                    onPressed: state.busy || state.tracks.isEmpty
                        ? null
                        : () => controller.exportSelected(fmt),
                    child: Text('Экспорт ${fmt.toUpperCase()}'),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            if (state.tracks.isEmpty)
              const Text('В плейлисте нет сохранённых треков')
            else
              for (var i = 0; i < state.tracks.length; i++)
                _TrackTile(
                  track: state.tracks[i],
                  index: i,
                  total: state.tracks.length,
                  onUp: i == 0 ? null : () => controller.moveTrack(i, -1),
                  onDown: i == state.tracks.length - 1
                      ? null
                      : () => controller.moveTrack(i, 1),
                  onRemove: () => controller.removeTrack(state.tracks[i].id),
                ),
          ],
        ],
      ),
    );
  }
}

class _TrackTile extends StatelessWidget {
  const _TrackTile({
    required this.track,
    required this.index,
    required this.total,
    required this.onUp,
    required this.onDown,
    required this.onRemove,
  });

  final rust.CanonicalTrack track;
  final int index;
  final int total;
  final VoidCallback? onUp;
  final VoidCallback? onDown;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Card(
      key: ValueKey('playlist-track-${track.id}'),
      child: ListTile(
        dense: true,
        leading: Text('${index + 1}'),
        title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          track.artists.join(', '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              key: ValueKey('playlist-track-${track.id}-up'),
              tooltip: 'Выше',
              onPressed: onUp,
              icon: const Icon(Icons.arrow_upward_rounded, size: 20),
            ),
            IconButton(
              key: ValueKey('playlist-track-${track.id}-down'),
              tooltip: 'Ниже',
              onPressed: onDown,
              icon: const Icon(Icons.arrow_downward_rounded, size: 20),
            ),
            IconButton(
              key: ValueKey('playlist-track-${track.id}-remove'),
              tooltip: 'Удалить из плейлиста',
              onPressed: onRemove,
              icon: const Icon(Icons.close_rounded, size: 20),
            ),
          ],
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
