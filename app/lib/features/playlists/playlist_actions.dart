import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database_repo.dart';
import '../../core/l10n.dart';
import '../../core/providers.dart';
import '../player/player_controller.dart';

/// Shows a dialog to add [item] (music track) to an existing or a new playlist.
Future<void> showAddToPlaylistDialog(
  BuildContext context,
  WidgetRef ref,
  PlayerQueueItem item,
) async {
  final track = item.track;
  if (track == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          context.tr('Этот тип воспроизведения нельзя добавить в плейлист'),
        ),
      ),
    );
    return;
  }
  final db = ref.read(appDatabaseProvider);
  await db.upsertTracks([track]);
  final playlists = await db.playlists();
  if (!context.mounted) return;
  final nameController = TextEditingController();
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Text(
        dialogContext.tr('Добавить в плейлист'),
        style: const TextStyle(
          fontWeight: FontWeight.w800,
          letterSpacing: -0.3,
        ),
      ),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${item.title}${item.artists.isEmpty ? '' : ' — ${item.artists.join(', ')}'}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5),
            ),
            const SizedBox(height: 8),
            if (playlists.isEmpty)
              Text(dialogContext.tr('Плейлистов пока нет — создайте новый')),
            for (final DbPlaylist playlist in playlists)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                shape: const StadiumBorder(),
                key: ValueKey('add-to-playlist-${playlist.id}'),
                leading: const Icon(Icons.playlist_play_rounded),
                title: Text(
                  playlist.name,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: playlist.isSmart
                    ? const Text('Smart Playlist')
                    : null,
                onTap: playlist.isSmart
                    ? null
                    : () async {
                        await db.addTrackToPlaylist(playlist.id, track.id);
                        if (dialogContext.mounted) {
                          Navigator.of(dialogContext).pop();
                        }
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                context.trArgs('Добавлено в «{0}»', [
                                  playlist.name,
                                ]),
                              ),
                            ),
                          );
                        }
                      },
              ),
            const Divider(height: 20),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('add-to-playlist-new-name'),
                    controller: nameController,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: dialogContext.tr('Новый плейлист…'),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const ValueKey('add-to-playlist-create'),
                  style: FilledButton.styleFrom(shape: const StadiumBorder()),
                  onPressed: () async {
                    final name = nameController.text.trim();
                    if (name.isEmpty) return;
                    final id = await db.createPlaylist(name: name);
                    await db.addTrackToPlaylist(id, track.id);
                    if (dialogContext.mounted) {
                      Navigator.of(dialogContext).pop();
                    }
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            context.trArgs('Создан плейлист «{0}»', [name]),
                          ),
                        ),
                      );
                    }
                  },
                  child: Text(dialogContext.tr('Создать')),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(shape: const StadiumBorder()),
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text(dialogContext.tr('Закрыть')),
        ),
      ],
    ),
  );
  nameController.dispose();
}
