import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_settings.dart';
import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../player/player_controller.dart';
import '../vpn/vpn_controller.dart';

class WaveState {
  const WaveState({
    this.config = const rust.WaveConfig(
      mood: rust.WaveMood.any,
      discoveryRatio: 0.3,
      vocalMode: rust.VocalMode.any,
      excludeArtists: [],
      historyWindowHours: 72,
    ),
    this.plan,
    this.candidates = const [],
    this.weights = const {},
    this.bans = const [],
    this.history = const [],
    this.wrapped,
    this.wrappedDays = 30,
    this.radar = const [],
    this.trackedArtists = const [],
    this.playlists = const [],
    this.smartResults = const {},
    this.loading = false,
    this.busy = false,
    this.error,
    this.info,
  });

  final rust.WaveConfig config;
  final rust.WavePlan? plan;
  final List<rust.CanonicalTrack> candidates;
  final Map<String, double> weights;
  final List<String> bans;
  final List<rust.PlaybackHistoryEvent> history;
  final rust.WrappedStats? wrapped;
  final int wrappedDays;
  final List<Map<String, Object?>> radar;
  final List<String> trackedArtists;
  final List<DbPlaylist> playlists;
  final Map<String, List<rust.CanonicalTrack>> smartResults;
  final bool loading;
  final bool busy;
  final String? error;
  final String? info;

  WaveState copyWith({
    rust.WaveConfig? config,
    rust.WavePlan? plan,
    bool clearPlan = false,
    List<rust.CanonicalTrack>? candidates,
    Map<String, double>? weights,
    List<String>? bans,
    List<rust.PlaybackHistoryEvent>? history,
    rust.WrappedStats? wrapped,
    int? wrappedDays,
    List<Map<String, Object?>>? radar,
    List<String>? trackedArtists,
    List<DbPlaylist>? playlists,
    Map<String, List<rust.CanonicalTrack>>? smartResults,
    bool? loading,
    bool? busy,
    String? error,
    String? info,
  }) => WaveState(
    config: config ?? this.config,
    plan: clearPlan ? null : (plan ?? this.plan),
    candidates: candidates ?? this.candidates,
    weights: weights ?? this.weights,
    bans: bans ?? this.bans,
    history: history ?? this.history,
    wrapped: wrapped ?? this.wrapped,
    wrappedDays: wrappedDays ?? this.wrappedDays,
    radar: radar ?? this.radar,
    trackedArtists: trackedArtists ?? this.trackedArtists,
    playlists: playlists ?? this.playlists,
    smartResults: smartResults ?? this.smartResults,
    loading: loading ?? this.loading,
    busy: busy ?? this.busy,
    error: error,
    info: info ?? this.info,
  );
}

class WaveController extends Notifier<WaveState> {
  late CoreBridge _bridge;

  @override
  WaveState build() {
    _bridge = ref.watch(coreBridgeProvider);
    return WaveState();
  }

  void updateConfig(rust.WaveConfig config) {
    state = state.copyWith(config: config, clearPlan: true);
  }

  Future<void> refresh() async {
    state = state.copyWith(loading: true, error: null);
    try {
      final db = ref.read(appDatabaseProvider);
      final lowPower = ref.read(appSettingsProvider).lowPower;
      final tracks = await db.recentTracks(limit: lowPower ? 200 : 2000);
      final weights = await db.allTasteWeights();
      final bans = await db.bannedWaveKeys();
      final history = await db.playHistory(limit: 1000);
      final radar = await db.releaseRadar();
      final artists = await db.trackedArtists();
      final playlists = await db.playlists();
      state = state.copyWith(
        candidates: tracks,
        weights: weights,
        bans: bans,
        history: history,
        radar: radar,
        trackedArtists: artists,
        playlists: playlists,
        loading: false,
      );
    } catch (error) {
      state = state.copyWith(loading: false, error: '$error');
    }
  }

  Future<void> generate() async {
    state = state.copyWith(busy: true, error: null);
    try {
      await refresh();
      final db = ref.read(appDatabaseProvider);
      final tracks = state.candidates;
      var pool = tracks;
      if (pool.isEmpty && !ref.read(appSettingsProvider).lowPower) {
        // Online candidate expansion: search a seed when the local library is empty.
        final (mode, proxy) = _route();
        final response = await _bridge.catalogSearch(
          query: 'популярная музыка',
          limit: 40,
          mode: mode,
          socksPort: proxy,
          includeYtm: true,
        );
        pool = response.tracks;
      }
      final profile = rust.TasteProfile(
        weights: state.weights,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      final plan = _bridge.waveGenerate(
        config: state.config,
        candidates: pool,
        profile: profile,
        history: state.history,
        bannedKeys: state.bans,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      state = state.copyWith(plan: plan, candidates: pool, busy: false);
      final hour = DateTime.now().hour;
      final bucket = switch (hour) {
        >= 5 && <= 11 => 'morning',
        >= 12 && <= 16 => 'day',
        >= 17 && <= 22 => 'evening',
        _ => 'night',
      };
      await db.saveTasteWeights(bucket, state.weights);
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Волна: $error');
    }
  }

  void playWave() {
    final tracks = state.plan?.tracks ?? const [];
    if (tracks.isEmpty) return;
    final items = [
      for (final t in tracks)
        PlayerQueueItem.fromCatalogTrack(t, context: 'wave'),
    ];
    final player = ref.read(playerControllerProvider.notifier);
    player.playQueue(items);
  }

  void playTracks(List<rust.CanonicalTrack> tracks, {String context = 'wave'}) {
    if (tracks.isEmpty) return;
    final items = [
      for (final t in tracks)
        PlayerQueueItem.fromCatalogTrack(t, context: context),
    ];
    ref.read(playerControllerProvider.notifier).playQueue(items);
  }

  Future<void> harmonicAutomix() async {
    final plan = state.plan;
    if (plan == null || plan.tracks.isEmpty) return;
    try {
      final db = ref.read(appDatabaseProvider);
      final featuresMap = await db.trackFeatures();
      final ids = <String>[];
      final features = <rust.TrackFeatures>[];
      for (final t in plan.tracks) {
        if (featuresMap.containsKey(t.id)) {
          ids.add(t.id);
          features.add(featuresMap[t.id]!);
        }
      }
      final ordered = _bridge.harmonicAutomix(
        tracks: plan.tracks,
        features: features,
        featureIds: ids,
      );
      state = state.copyWith(
        plan: rust.WavePlan(
          tracks: ordered,
          scores: plan.scores,
          reason: '${plan.reason} · harmonic automix',
        ),
      );
    } catch (error) {
      state = state.copyWith(error: 'Automix: $error');
    }
  }

  Future<void> computeWrapped({int days = 30}) async {
    try {
      await refresh();
      final now = DateTime.now().millisecondsSinceEpoch;
      final start = days <= 0 ? 0 : now - days * 86400000;
      final stats = _bridge.wrappedStats(
        events: state.history,
        tracks: state.candidates,
        periodStartMs: start,
        periodEndMs: now,
      );
      state = state.copyWith(wrapped: stats, wrappedDays: days, error: null);
    } catch (error) {
      state = state.copyWith(error: 'Wrapped: $error');
    }
  }

  Future<void> ban(String type, String key, {String? reason}) async {
    try {
      final db = ref.read(appDatabaseProvider);
      await db.addBan(type, key, reason: reason);
      state = state.copyWith(bans: await db.bannedWaveKeys());
    } catch (error) {
      state = state.copyWith(error: '$error');
    }
  }

  Future<void> unban(String composite) async {
    final sep = composite.indexOf(':');
    if (sep <= 0) return;
    try {
      final db = ref.read(appDatabaseProvider);
      await db.removeBan(
        composite.substring(0, sep),
        composite.substring(sep + 1),
      );
      state = state.copyWith(bans: await db.bannedWaveKeys());
    } catch (error) {
      state = state.copyWith(error: '$error');
    }
  }

  Future<void> adjustWeight(String key, double delta) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final profile = rust.TasteProfile(weights: state.weights, updatedAtMs: now);
    final next = _bridge.waveAddWeight(
      profile: profile,
      key: key,
      delta: delta,
      nowMs: now,
    );
    final hour = DateTime.now().hour;
    final bucket = switch (hour) {
      >= 5 && <= 11 => 'morning',
      >= 12 && <= 16 => 'day',
      >= 17 && <= 22 => 'evening',
      _ => 'night',
    };
    try {
      final db = ref.read(appDatabaseProvider);
      await db.saveTasteWeights(bucket, next.weights);
      state = state.copyWith(weights: next.weights, error: null);
    } catch (error) {
      state = state.copyWith(error: '$error');
    }
  }

  Future<void> trackArtist(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    try {
      final db = ref.read(appDatabaseProvider);
      await db.addTrackedArtist(trimmed);
      state = state.copyWith(trackedArtists: await db.trackedArtists());
    } catch (error) {
      state = state.copyWith(error: '$error');
    }
  }

  Future<void> checkReleases() async {
    state = state.copyWith(busy: true, error: null);
    try {
      await refresh();
      final artists = state.trackedArtists;
      final (mode, proxy) = _route();
      final db = ref.read(appDatabaseProvider);
      final errors = <String>[];
      for (final artist in artists) {
        try {
          final releases = await _bridge.catalogArtistReleases(
            artist: artist,
            mode: mode,
            socksPort: proxy,
          );
          await db.saveReleaseReleases(releases, artist.toLowerCase().trim());
        } catch (error) {
          errors.add('$artist: $error');
        }
      }
      state = state.copyWith(
        busy: false,
        radar: await db.releaseRadar(),
        error: errors.isEmpty ? null : errors.join('; '),
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: '$error');
    }
  }

  Future<void> createPlaylist(
    String name,
    String description, {
    bool isSmart = false,
    String? rulesJson,
  }) async {
    try {
      final db = ref.read(appDatabaseProvider);
      await db.createPlaylist(
        name: name,
        description: description.isEmpty ? null : description,
        isSmart: isSmart,
        smartRulesJson: rulesJson,
      );
      state = state.copyWith(playlists: await db.playlists());
    } catch (error) {
      state = state.copyWith(error: '$error');
    }
  }

  Future<void> deletePlaylist(String id) async {
    try {
      final db = ref.read(appDatabaseProvider);
      await db.deletePlaylist(id);
      state = state.copyWith(playlists: await db.playlists());
    } catch (error) {
      state = state.copyWith(error: '$error');
    }
  }

  Future<void> runSmartPlaylist(DbPlaylist playlist) async {
    try {
      await refresh();
      final db = ref.read(appDatabaseProvider);
      final featuresMap = await db.trackFeatures();
      final ids = featuresMap.keys.toList();
      final features = [for (final id in ids) featuresMap[id]!];
      final result = _bridge.smartPlaylistFilter(
        tracks: state.candidates,
        rulesJson: playlist.smartRulesJson ?? '{}',
        features: features,
        featureIds: ids,
        history: state.history,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      state = state.copyWith(
        smartResults: {...state.smartResults, playlist.id: result},
      );
    } catch (error) {
      state = state.copyWith(error: 'Smart playlist: $error');
    }
  }

  Future<void> saveFeature(
    String trackId, {
    double? bpm,
    String? key,
    double? energy,
  }) async {
    try {
      final features = _bridge.trackFeatures(
        bpm: bpm,
        key: key,
        energy: energy,
      );
      final db = ref.read(appDatabaseProvider);
      await db.saveFeatures(
        trackId,
        bpm: features.bpm,
        camelot: features.camelot,
        energy: features.energy,
      );
    } catch (error) {
      state = state.copyWith(error: '$error');
    }
  }

  /// Analyzes BPM/Camelot/energy for every local track with `analyzeTrackFile`
  /// (WAV natively, FLAC/MP3/Opus via external ffmpeg) and persists `track_features`.
  Future<int> analyzeLocalTracks() async {
    state = state.copyWith(busy: true, error: null, info: null);
    var analyzed = 0;
    final errors = <String>[];
    try {
      await refresh();
      final db = ref.read(appDatabaseProvider);
      final tracks = state.candidates
          .where((t) => t.localPath != null && t.localPath!.isNotEmpty)
          .toList();
      for (final track in tracks) {
        try {
          final features = await _bridge.analyzeTrackFile(
            path: track.localPath!,
          );
          await db.saveFeatures(
            track.id,
            bpm: features.bpm?.toDouble(),
            camelot: features.camelot,
            energy: features.energy?.toDouble(),
          );
          analyzed++;
        } catch (error) {
          errors.add('${track.title}: $error');
        }
      }
      state = state.copyWith(
        busy: false,
        info: 'Проанализировано треков: $analyzed из ${tracks.length}',
        error: errors.isEmpty
            ? null
            : 'Не проанализировано ${errors.length}: ${errors.first}',
      );
      return analyzed;
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Анализ: $error');
      return analyzed;
    }
  }

  /// Enriched smart playlist rule builder helper (used by UI forms).
  static String buildRulesJson({
    String? artist,
    bool onlyLossless = false,
    int? addedWithinDays,
    int? notPlayedWithinDays,
    double? minBpm,
    double? maxBpm,
    String? camelotPrefix,
    int? limit,
  }) {
    final map = <String, dynamic>{
      if (artist != null && artist.trim().isNotEmpty) 'artist': artist.trim(),
      if (onlyLossless) 'only_lossless': true,
      'added_within_days': ?addedWithinDays,
      'not_played_within_days': ?notPlayedWithinDays,
      'min_bpm': ?minBpm,
      'max_bpm': ?maxBpm,
      if (camelotPrefix != null && camelotPrefix.trim().isNotEmpty)
        'camelot_prefix': camelotPrefix.trim(),
      'limit': ?limit,
    };
    return jsonEncode(map);
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxy = vpn.isRunning ? vpn.status.proxyPort : null;
    return (proxy == null ? rust.VpnMode.directOnly : rust.VpnMode.auto, proxy);
  }
}

final waveControllerProvider = NotifierProvider<WaveController, WaveState>(
  WaveController.new,
);
