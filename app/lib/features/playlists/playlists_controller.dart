import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../player/player_controller.dart';
import 'smart_rules.dart';

class PlaylistsState {
  const PlaylistsState({
    this.playlists = const [],
    this.selected,
    this.tracks = const [],
    this.exportedPath,
    this.busy = false,
    this.error,
    this.info,
    this.smartRuleset,
    this.smartRuleErrors = const [],
    this.smartLegacy = false,
    this.smartLegacyNotes = const [],
    this.smartPreviews = const {},
  });

  final List<DbPlaylist> playlists;
  final DbPlaylist? selected;
  final List<rust.CanonicalTrack> tracks;
  final String? exportedPath;
  final bool busy;
  final String? error;
  final String? info;

  /// Editable ruleset of the selected smart playlist (converted best-effort from legacy JSON
  /// when the stored payload uses the old Wave format).
  final SmartRuleset? smartRuleset;

  /// Rules errors of the selected smart playlist (empty when valid).
  final List<String> smartRuleErrors;

  /// Whether the selected smart playlist still stores legacy Wave JSON.
  final bool smartLegacy;

  /// Legacy-only fields that will be dropped when the legacy rules are saved as v1.
  final List<String> smartLegacyNotes;

  /// Evaluated tracks per smart playlist id (populated once per [PlaylistsController.load]).
  final Map<String, List<rust.CanonicalTrack>> smartPreviews;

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
    SmartRuleset? smartRuleset,
    bool clearSmartRuleset = false,
    List<String>? smartRuleErrors,
    bool? smartLegacy,
    List<String>? smartLegacyNotes,
    Map<String, List<rust.CanonicalTrack>>? smartPreviews,
  }) => PlaylistsState(
    playlists: playlists ?? this.playlists,
    selected: clearSelected ? null : (selected ?? this.selected),
    tracks: tracks ?? this.tracks,
    exportedPath: clearExport ? null : (exportedPath ?? this.exportedPath),
    busy: busy ?? this.busy,
    error: clearMessages ? null : (error ?? this.error),
    info: clearMessages ? null : (info ?? this.info),
    smartRuleset: clearSmartRuleset
        ? null
        : (smartRuleset ?? this.smartRuleset),
    smartRuleErrors: smartRuleErrors ?? this.smartRuleErrors,
    smartLegacy: smartLegacy ?? this.smartLegacy,
    smartLegacyNotes: smartLegacyNotes ?? this.smartLegacyNotes,
    smartPreviews: smartPreviews ?? this.smartPreviews,
  );
}

class _SmartEvaluation {
  const _SmartEvaluation({
    required this.ruleset,
    required this.tracks,
    this.errors = const [],
    this.legacy = false,
    this.legacyNotes = const [],
  });

  final SmartRuleset ruleset;
  final List<rust.CanonicalTrack> tracks;
  final List<String> errors;
  final bool legacy;
  final List<String> legacyNotes;
}

class _SmartCacheEntry {
  const _SmartCacheEntry(this.rulesJson, this.evaluation);

  final String rulesJson;
  final _SmartEvaluation evaluation;
}

class PlaylistsController extends Notifier<PlaylistsState> {
  late CoreBridge _bridge;

  SmartEvaluationContext? _smartContext;
  Future<SmartEvaluationContext>? _smartContextFuture;
  Map<String, int>? _lastPlayedAtMs;
  Future<Map<String, int>>? _lastPlayedFuture;
  final Map<String, _SmartCacheEntry> _smartCache = {};

  @override
  PlaylistsState build() {
    _bridge = ref.watch(coreBridgeProvider);
    return const PlaylistsState();
  }

  void _resetSmartSnapshot() {
    _smartContext = null;
    _smartContextFuture = null;
    _lastPlayedAtMs = null;
    _lastPlayedFuture = null;
  }

  void _resetSmartCaches() {
    _resetSmartSnapshot();
    _smartCache.clear();
  }

  /// Cached evaluation snapshot; `null` until the first smart playlist is evaluated.
  SmartEvaluationContext? get cachedSmartContext => _smartContext;

  Future<void> load() async {
    _resetSmartCaches();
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
        smartPreviews: const {},
      );
      final previews = <String, List<rust.CanonicalTrack>>{};
      for (final playlist in playlists) {
        if (!playlist.isSmart) continue;
        final evaluation = await _evaluateSmartPlaylist(playlist);
        previews[playlist.id] = evaluation.tracks;
      }
      state = state.copyWith(smartPreviews: previews);
      if (selected != null) {
        await _loadTracks(selected);
      } else if (current != null) {
        state = state.copyWith(
          tracks: const [],
          clearSmartRuleset: true,
          smartRuleErrors: const [],
          smartLegacy: false,
          smartLegacyNotes: const [],
        );
      }
    } catch (error) {
      state = state.copyWith(error: 'Плейлисты: $error');
    }
  }

  /// Loads the data snapshot required to evaluate smart playlist rules in Dart.
  /// Memoized until the next [load] refresh so cards/editor reuse one library scan.
  Future<SmartEvaluationContext> loadSmartContext() => _ensureSmartContext();

  Future<SmartEvaluationContext> _ensureSmartContext() {
    final existing = _smartContextFuture;
    if (existing != null) return existing;
    final future = _fetchSmartContext();
    _smartContextFuture = future;
    unawaited(
      future.then<void>(
        (context) {
          _smartContext = context;
        },
        onError: (Object _) {
          if (identical(_smartContextFuture, future)) {
            _smartContextFuture = null;
          }
        },
      ),
    );
    return future;
  }

  Future<SmartEvaluationContext> _fetchSmartContext() async {
    final db = ref.read(appDatabaseProvider);
    final bundle = await db.allTracksWithFeatures();
    final favorites = (await db.favoriteTrackIds()).toSet();
    final cutoff =
        DateTime.now().millisecondsSinceEpoch -
        kPlayedRecentlyWindowDays * 24 * 60 * 60 * 1000;
    final recentlyPlayed = await db.recentPlayedTrackIds(sinceMs: cutoff);
    return SmartEvaluationContext(
      tracks: bundle.tracks,
      features: bundle.features,
      favoriteIds: favorites,
      playedRecentlyIds: recentlyPlayed,
    );
  }

  Future<Map<String, int>> _ensureLastPlayed() {
    final cached = _lastPlayedAtMs;
    if (cached != null) return Future.value(cached);
    final existing = _lastPlayedFuture;
    if (existing != null) return existing;
    final future = _fetchLastPlayed();
    _lastPlayedFuture = future;
    unawaited(
      future.then<void>(
        (map) {
          _lastPlayedAtMs = map;
        },
        onError: (Object _) {
          if (identical(_lastPlayedFuture, future)) {
            _lastPlayedFuture = null;
          }
        },
      ),
    );
    return future;
  }

  Future<Map<String, int>> _fetchLastPlayed() async {
    final events = await ref
        .read(appDatabaseProvider)
        .playHistory(limit: 100000);
    final lastPlayed = <String, int>{};
    for (final event in events) {
      if (event.trackId.isEmpty) continue;
      final started = event.startedAtMs;
      final previous = lastPlayed[event.trackId];
      if (previous == null || started > previous) {
        lastPlayed[event.trackId] = started;
      }
    }
    return lastPlayed;
  }

  Future<_SmartEvaluation> _evaluateSmartPlaylist(DbPlaylist playlist) async {
    final raw = playlist.smartRulesJson ?? '';
    final cached = _smartCache[playlist.id];
    if (cached != null && cached.rulesJson == raw) return cached.evaluation;
    final evaluation = await _computeSmartEvaluation(raw);
    _smartCache[playlist.id] = _SmartCacheEntry(raw, evaluation);
    return evaluation;
  }

  Future<_SmartEvaluation> _computeSmartEvaluation(String raw) async {
    switch (classifySmartRulesJson(raw)) {
      case SmartRulesFormat.empty:
        return const _SmartEvaluation(ruleset: SmartRuleset(), tracks: []);
      case SmartRulesFormat.malformed:
        return const _SmartEvaluation(
          ruleset: SmartRuleset(),
          tracks: [],
          errors: ['Правила не являются корректным JSON'],
        );
      case SmartRulesFormat.v1:
        try {
          final ruleset = SmartRuleset.decodeStrict(raw);
          final errors = ruleset.validate();
          if (errors.isNotEmpty) {
            return _SmartEvaluation(
              ruleset: ruleset,
              tracks: const [],
              errors: errors,
            );
          }
          if (ruleset.rules.isEmpty) {
            return _SmartEvaluation(ruleset: ruleset, tracks: const []);
          }
          final context = await _ensureSmartContext();
          return _SmartEvaluation(
            ruleset: ruleset,
            tracks: context.evaluate(ruleset),
          );
        } on FormatException catch (error) {
          return _SmartEvaluation(
            ruleset: const SmartRuleset(),
            tracks: const [],
            errors: [error.message],
          );
        }
      case SmartRulesFormat.legacy:
        final legacy = LegacySmartRules.parse(raw);
        final context = await _ensureSmartContext();
        final lastPlayed = await _ensureLastPlayed();
        final tracks = evaluateLegacyRules(
          legacy,
          tracks: context.tracks,
          features: context.features,
          favoriteIds: context.favoriteIds,
          lastPlayedAtMs: lastPlayed,
          nowMs: DateTime.now().millisecondsSinceEpoch,
        );
        return _SmartEvaluation(
          ruleset: legacy.toRuleset(),
          tracks: tracks,
          legacy: true,
          legacyNotes: legacy.unsupportedInV1,
        );
    }
  }

  Future<void> _loadTracks(DbPlaylist playlist) async {
    final db = ref.read(appDatabaseProvider);
    if (playlist.isSmart) {
      final evaluation = await _evaluateSmartPlaylist(playlist);
      state = state.copyWith(
        selected: playlist,
        tracks: evaluation.tracks,
        smartRuleset: evaluation.ruleset,
        smartRuleErrors: evaluation.errors,
        smartLegacy: evaluation.legacy,
        smartLegacyNotes: evaluation.legacyNotes,
        smartPreviews: {...state.smartPreviews, playlist.id: evaluation.tracks},
      );
      return;
    }
    final ids = await db.playlistTrackIds(playlist.id);
    final tracks = await db.tracksByIds(ids);
    state = state.copyWith(
      selected: playlist,
      tracks: tracks,
      clearSmartRuleset: true,
      smartRuleErrors: const [],
      smartLegacy: false,
      smartLegacyNotes: const [],
    );
  }

  /// Computes the current track list of [playlist]: evaluated rules for smart playlists,
  /// stored `playlist_tracks` otherwise. Smart evaluations reuse the cached context and result.
  Future<List<rust.CanonicalTrack>> computeSmartTracks(
    DbPlaylist playlist,
  ) async {
    final db = ref.read(appDatabaseProvider);
    if (!playlist.isSmart) {
      final ids = await db.playlistTrackIds(playlist.id);
      return ids.isEmpty ? const [] : db.tracksByIds(ids);
    }
    final evaluation = await _evaluateSmartPlaylist(playlist);
    return evaluation.tracks;
  }

  /// Validates and persists the ruleset of the selected smart playlist, then re-evaluates
  /// its track list. Returns validation/persistence errors (empty list on success).
  Future<List<String>> saveSmartRules(SmartRuleset ruleset) async {
    final selected = state.selected;
    if (selected == null) return const ['Плейлист не выбран'];
    if (!selected.isSmart) return const ['Плейлист не является умным'];
    final errors = ruleset.validate();
    if (errors.isNotEmpty) {
      state = state.copyWith(smartRuleErrors: errors);
      return errors;
    }
    try {
      final db = ref.read(appDatabaseProvider);
      final updatedOk = await db.updatePlaylistSmartRules(
        selected.id,
        ruleset.encode(),
      );
      if (!updatedOk) {
        const message = 'Не удалось сохранить правила: плейлист не найден';
        state = state.copyWith(
          smartRuleErrors: const [message],
          error: message,
        );
        return const [message];
      }
      // Rules may include favorite/history predicates; refresh the cached library snapshot so
      // explicit saves evaluate against the current favorites and play history.
      _resetSmartCaches();
      final playlists = await db.playlists();
      DbPlaylist? updated;
      for (final playlist in playlists) {
        if (playlist.id == selected.id) updated = playlist;
      }
      state = state.copyWith(
        playlists: playlists,
        clearMessages: true,
        smartRuleErrors: const [],
        smartLegacy: false,
        smartLegacyNotes: const [],
      );
      if (updated != null) {
        await _loadTracks(updated);
        state = state.copyWith(
          smartRuleErrors: const [],
          smartLegacy: false,
          smartLegacyNotes: const [],
          info: 'Правила сохранены · треков: ${state.tracks.length}',
        );
      }
      return const [];
    } catch (error) {
      final message = 'Сохранение правил: $error';
      state = state.copyWith(error: message, smartRuleErrors: [message]);
      return [message];
    }
  }

  Future<void> openPlaylist(DbPlaylist playlist) async {
    state = state.copyWith(clearMessages: true);
    try {
      await _loadTracks(playlist);
    } catch (error) {
      state = state.copyWith(error: 'Плейлист: $error');
    }
  }

  Future<String?> createPlaylist(String name, {bool isSmart = false}) async {
    final clean = name.trim();
    if (clean.isEmpty) {
      state = state.copyWith(error: 'Введите название плейлиста');
      return null;
    }
    try {
      final db = ref.read(appDatabaseProvider);
      final id = await db.createPlaylist(
        name: clean,
        isSmart: isSmart,
        smartRulesJson: isSmart ? const SmartRuleset().encode() : null,
      );
      final playlists = await db.playlists();
      DbPlaylist? created;
      for (final playlist in playlists) {
        if (playlist.id == id) created = playlist;
      }
      state = state.copyWith(
        playlists: playlists,
        selected: created,
        tracks: const [],
        clearSmartRuleset: !isSmart,
        smartRuleset: isSmart ? const SmartRuleset() : null,
        smartRuleErrors: const [],
        smartLegacy: false,
        smartLegacyNotes: const [],
        smartPreviews: isSmart && created != null
            ? {...state.smartPreviews, created.id: const []}
            : state.smartPreviews,
        info: isSmart
            ? 'Создан умный плейлист «$clean» — добавьте правила'
            : 'Создан плейлист «$clean»',
        clearMessages: true,
      );
      if (created != null) {
        await _loadTracks(created);
      }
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
      _smartCache.remove(id);
      final previews = {...state.smartPreviews}..remove(id);
      final playlists = await db.playlists();
      state = state.copyWith(
        playlists: playlists,
        clearSelected: removedSelected,
        tracks: removedSelected ? const [] : state.tracks,
        clearSmartRuleset: removedSelected,
        smartRuleErrors: removedSelected ? const [] : state.smartRuleErrors,
        smartLegacy: removedSelected ? false : state.smartLegacy,
        smartLegacyNotes: removedSelected ? const [] : state.smartLegacyNotes,
        smartPreviews: previews,
        info: 'Плейлист удалён',
      );
    } catch (error) {
      state = state.copyWith(error: 'Удаление плейлиста: $error');
    }
  }

  Future<void> removeTrack(String trackId) async {
    final selected = state.selected;
    if (selected == null || selected.isSmart) return;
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
    if (selected == null || selected.isSmart) return;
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
