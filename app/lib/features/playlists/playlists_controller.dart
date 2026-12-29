import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../player/player_controller.dart';

class PlaylistsState {
  const PlaylistsState({
    this.playlists = const [],
    this.selected,
    this.tracks = const [],
    this.exportedPath,
    this.busy = false,
    this.error,
    this.info,
  });

  final List<DbPlaylist> playlists;
  final DbPlaylist? selected;
  final List<rust.CanonicalTrack> tracks;
  final String? exportedPath;
  final bool busy;
  final String? error;
  final String? info;

  PlaylistsState copyWith({
    List<DbPlaylist>? playlists,
    DbPlaylist? selected,
    bool clearSelected = false,
    List<rust.CanonicalTrack>? tracks,
    String? exportedPath,
    bool clearExport = false,
    bool? busy,
    String? error,
    String? info,
    bool clearMessages = false,
  }) => PlaylistsState(
    playlists: playlists ?? this.playlists,
    selected: clearSelected ? null : (selected ?? this.selected),
    tracks: tracks ?? this.tracks,
    exportedPath: clearExport ? null : (exportedPath ?? this.exportedPath),
    busy: busy ?? this.busy,
    error: clearMessages ? null : (error ?? this.error),
    info: clearMessages ? null : (info ?? this.info),
  );
}

class PlaylistsController extends Notifier<PlaylistsState> {
  late CoreBridge _bridge;

  @override
  PlaylistsState build() {
    _bridge = ref.watch(coreBridgeProvider);
    return const PlaylistsState();
  }

  Future<void> load() async {
    try {
      final playlists = await ref.read(appDatabaseProvider).playlists();
      DbPlaylist? selected;
      final current = state.selected;
      if (current != null) {
        for (final playlist in playlists) {
          if (playlist.id == current.id) {
            selected = playlist;
            break;
          }
        }
      }
      state = state.copyWith(
        playlists: playlists,
        selected: selected,
        clearSelected: selected == null && current != null,
      );
      if (selected != null) {
        await _loadTracks(selected);
      } else if (current != null) {
        state = state.copyWith(tracks: const []);
      }
    } catch (error) {
      state = state.copyWith(error: 'Плейлисты: $error');
    }
  }

  Future<void> _loadTracks(DbPlaylist playlist) async {
    final db = ref.read(appDatabaseProvider);
    final ids = await db.playlistTrackIds(playlist.id);
    final tracks = await db.tracksByIds(ids);
    state = state.copyWith(selected: playlist, tracks: tracks);
  }

  Future<void> openPlaylist(DbPlaylist playlist) async {
    state = state.copyWith(clearMessages: true);
    try {
      await _loadTracks(playlist);
    } catch (error) {
      state = state.copyWith(error: 'Плейлист: $error');
    }
  }

  Future<String?> createPlaylist(String name) async {
    final clean = name.trim();
    if (clean.isEmpty) {
      state = state.copyWith(error: 'Введите название плейлиста');
      return null;
    }
    try {
      final db = ref.read(appDatabaseProvider);
      final id = await db.createPlaylist(name: clean);
      final playlists = await db.playlists();
      DbPlaylist? created;
      for (final playlist in playlists) {
        if (playlist.id == id) created = playlist;
      }
      state = state.copyWith(
        playlists: playlists,
        selected: created,
        tracks: const [],
        info: 'Создан плейлист «$clean»',
        clearMessages: true,
      );
      return id;
    } catch (error) {
      state = state.copyWith(error: 'Создание плейлиста: $error');
      return null;
    }
  }

  Future<void> deletePlaylist(String id) async {
    try {
      final db = ref.read(appDatabaseProvider);
      await db.deletePlaylist(id);
      final selected = state.selected;
      final removedSelected = selected?.id == id;
      final playlists = await db.playlists();
      state = state.copyWith(
        playlists: playlists,
        clearSelected: removedSelected,
        tracks: removedSelected ? const [] : state.tracks,
        info: 'Плейлист удалён',
      );
    } catch (error) {
      state = state.copyWith(error: 'Удаление плейлиста: $error');
    }
  }

  Future<void> removeTrack(String trackId) async {
    final selected = state.selected;
    if (selected == null) return;
    try {
      await ref
          .read(appDatabaseProvider)
          .removeTrackFromPlaylist(selected.id, trackId);
      await _loadTracks(selected);
      state = state.copyWith(info: 'Трек удалён из плейлиста');
    } catch (error) {
      state = state.copyWith(error: 'Удаление трека: $error');
    }
  }

  Future<void> moveTrack(int index, int delta) async {
    final selected = state.selected;
    if (selected == null) return;
    final target = index + delta;
    if (target < 0 || target >= state.tracks.length) return;
    final order = [for (final track in state.tracks) track.id];
    final moved = order.removeAt(index);
    order.insert(target, moved);
    try {
      await ref
          .read(appDatabaseProvider)
          .reorderPlaylistTracks(selected.id, order);
      await _loadTracks(selected);
    } catch (error) {
      state = state.copyWith(error: 'Порядок треков: $error');
    }
  }

  void playSelected() {
    final tracks = state.tracks;
    if (tracks.isEmpty) return;
    ref.read(playerControllerProvider.notifier).playQueue([
      for (final track in tracks)
        PlayerQueueItem.fromCatalogTrack(track, context: 'playlist'),
    ]);
  }

  Future<String> _writeExport(String fileName, String content) async {
    final root = ref.read(storageRootProvider);
    final dir = Directory(p.join(root, 'exports'));
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, fileName));
    await file.writeAsString(content, flush: true);
    state = state.copyWith(exportedPath: file.path);
    return file.path;
  }

  Future<void> exportSelected(String format) async {
    final selected = state.selected;
    final tracks = state.tracks;
    if (selected == null || tracks.isEmpty) {
      state = state.copyWith(error: 'Плейлист пуст');
      return;
    }
    state = state.copyWith(busy: true, clearMessages: true, clearExport: true);
    try {
      final text = await _bridge.playlistExport(
        name: selected.name,
        tracks: tracks,
        format: format,
      );
      final ext = switch (format.toLowerCase()) {
        'm3u' || 'm3u8' => 'm3u8',
        'csv' => 'csv',
        _ => 'json',
      };
      final safeName = selected.name
          .replaceAll(RegExp(r'[^\w\s.-]'), '_')
          .trim()
          .replaceAll(RegExp(r'\s+'), '_');
      final path = await _writeExport(
        '${safeName.isEmpty ? 'playlist' : safeName}.$ext',
        text,
      );
      state = state.copyWith(
        busy: false,
        info: 'Экспортировано треков: ${tracks.length} → $path',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Экспорт: $error');
    }
  }

  Future<void> exportFavorites() async {
    state = state.copyWith(busy: true, clearMessages: true, clearExport: true);
    try {
      final db = ref.read(appDatabaseProvider);
      final tracks = await db.tracksByIds(await db.favoriteTrackIds());
      if (tracks.isEmpty) {
        state = state.copyWith(busy: false, error: 'Избранное пусто');
        return;
      }
      final text = await _bridge.playlistExport(
        name: 'Избранное',
        tracks: tracks,
        format: 'm3u8',
      );
      final path = await _writeExport('favorites.m3u8', text);
      state = state.copyWith(
        busy: false,
        info: 'Избранное: ${tracks.length} трек(ов) → $path',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Экспорт избранного: $error');
    }
  }

  Future<void> exportRadioStations() async {
    state = state.copyWith(busy: true, clearMessages: true, clearExport: true);
    try {
      final stations = await ref.read(appDatabaseProvider).savedRadioStations();
      if (stations.isEmpty) {
        state = state.copyWith(
          busy: false,
          error: 'Сохранённых радиостанций нет',
        );
        return;
      }
      final text = _bridge.radioExportM3U(stations: stations);
      final path = await _writeExport('radio.m3u', text);
      state = state.copyWith(
        busy: false,
        info: 'Радиостанций: ${stations.length} → $path',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Экспорт радио: $error');
    }
  }

  Future<void> saveQueueAsPlaylist(String name) async {
    try {
      final id = await ref
          .read(playerControllerProvider.notifier)
          .saveQueueAsPlaylist(name);
      if (id == null) {
        state = state.copyWith(error: 'В очереди нет треков с метаданными');
        return;
      }
      final playlists = await ref.read(appDatabaseProvider).playlists();
      DbPlaylist? created;
      for (final playlist in playlists) {
        if (playlist.id == id) created = playlist;
      }
      state = state.copyWith(
        playlists: playlists,
        info: 'Очередь сохранена как плейлист',
      );
      if (created != null) await _loadTracks(created);
    } catch (error) {
      state = state.copyWith(error: 'Сохранение очереди: $error');
    }
  }
}

final playlistsControllerProvider =
    NotifierProvider<PlaylistsController, PlaylistsState>(
      PlaylistsController.new,
    );
