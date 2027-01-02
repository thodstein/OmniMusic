import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_settings.dart';
import '../../core/core_bridge.dart';
import '../../core/database/app_database.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../player/player_controller.dart';
import '../playlists/smart_rules.dart';
import '../settings/sources_controller.dart';
import '../vpn/vpn_controller.dart';

/// One Deezer Flow tuner (mood/theme preset) returned by `deezerFlowTunersJson`.
class WaveFlowTuner {
  const WaveFlowTuner({required this.id, required this.title});

  final String id;
  final String title;

  /// Parses the Rust payload `[{"id":"...","title":"..."}]`, skipping malformed rows.
  /// Throws a [FormatException] with a Russian message when the payload is not JSON list.
  static List<WaveFlowTuner> parseList(String raw) {
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      throw const FormatException('некорректный формат списка тюнеров');
    }
    if (decoded is! List) {
      throw const FormatException('некорректный формат списка тюнеров');
    }
    final seen = <String>{};
    final out = <WaveFlowTuner>[];
    for (final item in decoded) {
      if (item is! Map) continue;
      final id = item['id'];
      final title = item['title'];
      if (id is! String || title is! String) continue;
      final cleanId = id.trim();
      final cleanTitle = title.trim();
      if (cleanId.isEmpty || cleanTitle.isEmpty) continue;
      if (!seen.add(cleanId)) continue;
      out.add(WaveFlowTuner(id: cleanId, title: cleanTitle));
    }
    return out;
  }
}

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
    this.banEntries = const [],
    this.history = const [],
    this.wrapped,
    this.wrappedDays = 30,
    this.radar = const [],
    this.trackedArtists = const [],
    this.playlists = const [],
    this.smartResults = const {},
    this.flowTuners = const [],
    this.flowTunersLoading = false,
    this.flowTunersLoaded = false,
    this.flowTunersError,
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
  final List<DbBanEntry> banEntries;
  final List<rust.PlaybackHistoryEvent> history;
  final rust.WrappedStats? wrapped;
  final int wrappedDays;
  final List<Map<String, Object?>> radar;
  final List<String> trackedArtists;
  final List<DbPlaylist> playlists;
  final Map<String, List<rust.CanonicalTrack>> smartResults;

  /// Deezer Flow tuners (`deezerFlowTunersJson`) available for the logged-in account.
  final List<WaveFlowTuner> flowTuners;
  final bool flowTunersLoading;

  /// True once a tuner-list load has completed successfully (even with an empty list).
  final bool flowTunersLoaded;

  /// Russian message describing why the tuner list could not be loaded.
  final String? flowTunersError;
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
    List<DbBanEntry>? banEntries,
    List<rust.PlaybackHistoryEvent>? history,
    rust.WrappedStats? wrapped,
    int? wrappedDays,
    List<Map<String, Object?>>? radar,
    List<String>? trackedArtists,
    List<DbPlaylist>? playlists,
    Map<String, List<rust.CanonicalTrack>>? smartResults,
    List<WaveFlowTuner>? flowTuners,
    bool? flowTunersLoading,
    bool? flowTunersLoaded,
    String? flowTunersError,
    bool clearFlowTunersError = false,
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
    banEntries: banEntries ?? this.banEntries,
    history: history ?? this.history,
    wrapped: wrapped ?? this.wrapped,
    wrappedDays: wrappedDays ?? this.wrappedDays,
    radar: radar ?? this.radar,
    trackedArtists: trackedArtists ?? this.trackedArtists,
    playlists: playlists ?? this.playlists,
    smartResults: smartResults ?? this.smartResults,
    flowTuners: flowTuners ?? this.flowTuners,
    flowTunersLoading: flowTunersLoading ?? this.flowTunersLoading,
    flowTunersLoaded: flowTunersLoaded ?? this.flowTunersLoaded,
    flowTunersError: clearFlowTunersError
        ? null
        : (flowTunersError ?? this.flowTunersError),
    loading: loading ?? this.loading,
    busy: busy ?? this.busy,
    error: error,
    info: info ?? this.info,
  );
}

class WaveController extends Notifier<WaveState> {
  late CoreBridge _bridge;

  static const _excludedArtistsKey = 'wave.exclude_artists';

  /// Authoritative excluded-artist list. Stored on the notifier (not only in [state]) because
  /// [build] re-runs whenever `appSettingsProvider` changes — e.g. right after every
  /// [updateConfig] — and must keep the exclusions that `AppSettingsState` does not carry.
  List<String> _excludedArtists = const [];
  bool _excludedLoaded = false;

  /// Deezer Flow tuner cache. Kept on the notifier for the same reason as
  /// [_excludedArtists]: picking a tuner persists `deezerFlowTuner` in app settings, which
  /// re-runs [build] and would otherwise drop the loaded tuner list.
  List<WaveFlowTuner> _flowTuners = const [];
  bool _flowTunersLoading = false;
  bool _flowTunersLoaded = false;
  String? _flowTunersError;

  @override
  WaveState build() {
    _bridge = ref.watch(coreBridgeProvider);
    final settings = ref.watch(appSettingsProvider);
    return WaveState(
      config: _configFromSettings(settings, excludeArtists: _excludedArtists),
      flowTuners: _flowTuners,
      flowTunersLoading: _flowTunersLoading,
      flowTunersLoaded: _flowTunersLoaded,
      flowTunersError: _flowTunersError,
    );
  }

  static rust.WaveConfig _configFromSettings(
    AppSettingsState s, {
    List<String> excludeArtists = const [],
  }) {
    final mood = rust.WaveMood.values.firstWhere(
      (m) => m.name == s.waveMood,
      orElse: () => rust.WaveMood.any,
    );
    final vocal = rust.VocalMode.values.firstWhere(
      (m) => m.name == s.waveVocalMode,
      orElse: () => rust.VocalMode.any,
    );
    return rust.WaveConfig(
      mood: mood,
      discoveryRatio: s.waveDiscoveryRatio,
      vocalMode: vocal,
      excludeArtists: excludeArtists,
      historyWindowHours: s.waveHistoryHours,
    );
  }

  static rust.WaveConfig _copyConfig(
    rust.WaveConfig c, {
    rust.WaveMood? mood,
    double? discoveryRatio,
    rust.VocalMode? vocalMode,
    List<String>? excludeArtists,
    int? historyWindowHours,
  }) {
    return rust.WaveConfig(
      mood: mood ?? c.mood,
      discoveryRatio: discoveryRatio ?? c.discoveryRatio,
      vocalMode: vocalMode ?? c.vocalMode,
      excludeArtists: excludeArtists ?? c.excludeArtists,
      historyWindowHours: historyWindowHours ?? c.historyWindowHours,
    );
  }

  static List<String> _dedupeArtists(Iterable<String> artists) {
    final seen = <String>{};
    final out = <String>[];
    for (final raw in artists) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      if (seen.add(trimmed.toLowerCase())) out.add(trimmed);
    }
    return out;
  }

  Future<List<String>> _loadExcludedArtists() async {
    try {
      final raw = await ref
          .read(appDatabaseProvider)
          .getSetting(_excludedArtistsKey);
      if (raw == null || raw.trim().isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return _dedupeArtists(decoded.whereType<String>());
      }
    } catch (error) {
      // Corrupt exclusion list falls back to the in-memory configuration.
      debugPrint(
        'OmniMusic: wave exclusions load skipped (${error.runtimeType})',
      );
    }
    return const [];
  }

  Future<void> _persistExcludedArtists(List<String> artists) async {
    try {
      await ref
          .read(appDatabaseProvider)
          .setSetting(_excludedArtistsKey, jsonEncode(artists));
    } catch (error) {
      // Best-effort persistence: the in-memory exclusions still apply.
      debugPrint(
        'OmniMusic: wave exclusions save skipped (${error.runtimeType})',
      );
    }
  }

  /// Loads persisted artist exclusions once and merges them with the live config.
  Future<void> _ensureExcludedLoaded() async {
    if (_excludedLoaded) return;
    _excludedLoaded = true;
    final stored = await _loadExcludedArtists();
    if (stored.isEmpty) return;
    final merged = _dedupeArtists([..._excludedArtists, ...stored]);
    if (_sameArtists(merged, _excludedArtists)) return;
    _excludedArtists = merged;
    state = state.copyWith(
      config: _copyConfig(state.config, excludeArtists: merged),
    );
  }

  static bool _sameArtists(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Applies the UI controls to the wave plan and persists them in app settings.
  void updateConfig(rust.WaveConfig config) {
    final exclusionsChanged = !_sameArtists(
      _excludedArtists,
      config.excludeArtists,
    );
    if (exclusionsChanged) _excludedArtists = config.excludeArtists;
    state = state.copyWith(config: config, clearPlan: true);
    unawaited(
      ref
          .read(appSettingsProvider.notifier)
          .setWaveConfig(
            mood: config.mood.name,
            vocalMode: config.vocalMode.name,
            discoveryRatio: config.discoveryRatio,
            historyHours: config.historyWindowHours,
          ),
    );
    if (exclusionsChanged) {
      unawaited(_persistExcludedArtists(config.excludeArtists));
    }
  }

  /// Adds an artist to [WaveConfig.excludeArtists] (case-insensitive, deduplicated).
  void addExcludedArtist(String artist) {
    final name = artist.trim();
    if (name.isEmpty) return;
    final next = _dedupeArtists([..._excludedArtists, name]);
    if (_sameArtists(next, _excludedArtists)) return;
    updateConfig(_copyConfig(state.config, excludeArtists: next));
  }

  /// Removes an artist from [WaveConfig.excludeArtists].
  void removeExcludedArtist(String artist) {
    final target = artist.trim().toLowerCase();
    if (target.isEmpty) return;
    final next = [
      for (final entry in _excludedArtists)
        if (entry.trim().toLowerCase() != target) entry,
    ];
    if (_sameArtists(next, _excludedArtists)) return;
    updateConfig(_copyConfig(state.config, excludeArtists: next));
  }

  Future<void> refresh() async {
    final settings = ref.read(appSettingsProvider);
    await _ensureExcludedLoaded();
    state = state.copyWith(
      config: _configFromSettings(settings, excludeArtists: _excludedArtists),
      loading: true,
      error: null,
    );
    try {
      final db = ref.read(appDatabaseProvider);
      final lowPower = settings.lowPower;
      final tracks = await db.recentTracks(limit: lowPower ? 200 : 2000);
      final weights = await db.allTasteWeights();
      final bans = await db.bannedWaveKeys();
      final banEntries = await db.banEntries();
      final history = await db.playHistory(limit: 1000);
      final radar = await db.releaseRadar();
      final artists = await db.trackedArtists();
      final playlists = await db.playlists();
      state = state.copyWith(
        // Keep the generated online pool while a plan is alive; refresh() only reloads the
        // local library snapshot and must not wipe the wave queue's candidates.
        candidates: tracks.isEmpty && state.plan != null
            ? state.candidates
            : tracks,
        weights: weights,
        bans: bans,
        banEntries: banEntries,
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

  /// Big primary action of «Моя волна»: generates a plan when needed and starts playback.
  Future<void> startWave() async {
    if (state.busy) return;
    if (state.plan == null || state.plan!.tracks.isEmpty) {
      await generate();
    }
    if (state.plan != null && state.plan!.tracks.isNotEmpty) {
      playWave();
    }
  }

  static rust.CatalogSearchResponse _emptyCatalogResponse() =>
      const rust.CatalogSearchResponse(
        tracks: [],
        providersOk: [],
        providerErrors: [],
      );

  /// Curated real-artist seeds for online expansion. Searching generic words like
  /// "popular music" makes Deezer/iTunes return tracks literally titled "Popular Music";
  /// artist seeds always yield real songs with working previews.
  List<String> _onlineSeeds(
    rust.WaveConfig config,
    Map<String, double> weights,
  ) {
    final seeds = <String>[];
    final excluded = {
      for (final artist in config.excludeArtists) artist.trim().toLowerCase(),
    };
    // Taste weights are keyed as `artist:<name>` / `track:<id>` / `genre:<name>`.
    // Only the artist name is a usable search seed: a raw `artist:кино` query (and any
    // `track:<uuid>` key) makes the catalog return unrelated junk, which then fails the
    // mood/vocal filters and collapses the wave to one or two tracks.
    final artists = <(String, double)>[];
    for (final entry in weights.entries) {
      if (entry.value <= 0) continue;
      final key = entry.key;
      final sep = key.indexOf(':');
      final type = sep > 0 ? key.substring(0, sep) : '';
      final value = (sep > 0 ? key.substring(sep + 1) : key).trim();
      if (type.isNotEmpty && type != 'artist') continue;
      if (value.length < 2 || value.contains('|') || value.contains(':')) {
        continue;
      }
      if (excluded.contains(value.toLowerCase())) continue;
      artists.add((value, entry.value));
    }
    artists.sort((a, b) => b.$2.compareTo(a.$2));
    for (final (name, _) in artists.take(2)) {
      seeds.add(name);
    }
    if (config.vocalMode == rust.VocalMode.russian) {
      // Russian-language wave: proven RU catalog seeds (full tracks resolve via the keyless catalog sources).
      seeds.addAll(const ['Кино', 'Земфира', 'Мираж', 'Макс Корж', 'Сплин']);
    } else if (config.vocalMode == rust.VocalMode.instrumental) {
      seeds.addAll(const ['Hans Zimmer', 'Ludovico Einaudi', 'Tycho']);
    } else if (config.vocalMode == rust.VocalMode.foreign) {
      // «Европейская волна»: pure EU/foreign seeds per mood, so the foreign vocal filter
      // never discards half of a RU-mixed seed list.
      switch (config.mood) {
        case rust.WaveMood.energetic:
          seeds.addAll(const [
            'Daft Punk',
            'The Prodigy',
            'Linkin Park',
            'Avicii',
          ]);
        case rust.WaveMood.invigorating:
          seeds.addAll(const [
            'Dua Lipa',
            'The Weeknd',
            'Bruno Mars',
            'Coldplay',
          ]);
        case rust.WaveMood.calm:
          seeds.addAll(const [
            'Coldplay',
            'Norah Jones',
            'Adele',
            'Jack Johnson',
          ]);
        case rust.WaveMood.focus:
          seeds.addAll(const [
            'Ólafur Arnalds',
            'Bonobo',
            'Brian Eno',
            'Hans Zimmer',
          ]);
        case rust.WaveMood.any:
          seeds.addAll(const [
            'The Weeknd',
            'Daft Punk',
            'Coldplay',
            'Rammstein',
            'Adele',
          ]);
      }
    } else {
      // «Любой»: each mood mixes RU and EU artists so the wave always contains quality
      // content from both scenes instead of a single-English list.
      switch (config.mood) {
        case rust.WaveMood.energetic:
          seeds.addAll(const [
            'Daft Punk',
            'The Prodigy',
            'Мумий Тролль',
            'Инстасамка',
          ]);
        case rust.WaveMood.invigorating:
          seeds.addAll(const [
            'Dua Lipa',
            'The Weeknd',
            'Макс Корж',
            'Земфира',
          ]);
        case rust.WaveMood.calm:
          seeds.addAll(const ['Coldplay', 'Земфира', 'Norah Jones', 'Кино']);
        case rust.WaveMood.focus:
          seeds.addAll(const [
            'Ólafur Arnalds',
            'Bonobo',
            'Сплин',
            'Brian Eno',
          ]);
        case rust.WaveMood.any:
          seeds.addAll(const ['The Weeknd', 'Кино', 'Daft Punk', 'Мираж']);
      }
    }
    return [
      for (final seed in seeds.toSet())
        if (!excluded.contains(seed.toLowerCase())) seed,
    ].take(7).toList();
  }

  /// Backup artist seeds used for a second expansion wave when the first wave returned too few
  /// new candidates (flaky/missing catalog provider or narrow seed overlap).
  List<String> _fallbackSeeds(rust.WaveConfig config) {
    if (config.vocalMode == rust.VocalMode.russian) {
      return const [
        'ДДТ',
        'Агата Кристи',
        'Наутилус Помпилиус',
        'Ленинград',
        'Мумий Тролль',
        'Чиж & Co',
      ];
    }
    if (config.vocalMode == rust.VocalMode.instrumental) {
      return const ['Max Richter', 'Nils Frahm', 'Ryuichi Sakamoto'];
    }
    if (config.vocalMode == rust.VocalMode.foreign) {
      return const [
        'Linkin Park',
        'Imagine Dragons',
        'Ed Sheeran',
        'Billie Eilish',
        'Radiohead',
        'Queen',
      ];
    }
    return const [
      'Кино',
      'Daft Punk',
      'The Weeknd',
      'Земфира',
      'Coldplay',
      'Мираж',
    ];
  }

  /// Runs one batch of catalog searches concurrently and appends unseen tracks to [pool].
  /// Returns how many new candidates were added.
  Future<int> _expandPoolFromSeeds({
    required List<String> queries,
    required List<rust.CanonicalTrack> pool,
    required Set<String> seen,
  }) async {
    if (queries.isEmpty) return 0;
    final (mode, proxy) = _route();
    final responses = await Future.wait([
      for (final query in queries)
        _bridge
            .catalogSearch(
              query: query,
              limit: 12,
              mode: mode,
              socksPort: proxy,
              includeYtm: true,
            )
            .then<({String query, rust.CatalogSearchResponse response})>(
              (response) => (query: query, response: response),
            )
            .catchError(
              (_) => (query: query, response: _emptyCatalogResponse()),
            ),
    ]);
    var added = 0;
    for (final entry in responses) {
      for (final track in entry.response.tracks) {
        // Skip junk entries whose title is just the seed word repeated.
        if (track.title.trim().isEmpty ||
            track.title.trim().toLowerCase() == entry.query.toLowerCase()) {
          continue;
        }
        if (seen.add(_dedupeKey(track.title, track.artists))) {
          pool.add(track);
          added++;
        }
      }
    }
    return added;
  }

  static String _dedupeKey(String title, List<String> artists) {
    final artist = artists.isEmpty ? '' : artists.first;
    return '${artist.toLowerCase().trim()}|${title.toLowerCase().trim()}';
  }

  Future<void> generate() async {
    state = state.copyWith(busy: true, error: null, info: null);
    try {
      await refresh();
      final db = ref.read(appDatabaseProvider);
      final local = state.candidates;
      final pool = <rust.CanonicalTrack>[...local];
      var expandedOnline = false;
      // Expand with keyless catalog candidates (Deezer/iTunes + YTM when reachable) whenever
      // discovery is requested or the local library is small. This is what makes the wave
      // actually playable in networks where YouTube is blocked: catalog previews fill the gaps.
      final settings = ref.read(appSettingsProvider);
      final wantOnline =
          !settings.lowPower &&
          (local.isEmpty ||
              local.length < 40 ||
              state.config.discoveryRatio > 0.15 ||
              state.weights.isNotEmpty);
      if (wantOnline) {
        final seen = {for (final t in pool) _dedupeKey(t.title, t.artists)};
        final seeds = _onlineSeeds(state.config, state.weights);
        // Run the seed searches concurrently: with per-provider timeouts inside the Rust
        // catalog the whole expansion stays within a couple of seconds.
        final firstWave = seeds.take(5).toList();
        var addedOnline = await _expandPoolFromSeeds(
          queries: firstWave,
          pool: pool,
          seen: seen,
        );
        // Second wave with the remaining seeds + curated backup artists when the providers
        // returned too little (flaky network, narrow overlap, blocked provider).
        if (addedOnline < 12) {
          final used = firstWave.toSet();
          final secondWave = <String>{
            ...seeds.where((seed) => !used.contains(seed)),
            ..._fallbackSeeds(state.config)
                .where((seed) => !used.contains(seed)),
          }.take(5).toList();
          addedOnline += await _expandPoolFromSeeds(
            queries: secondWave,
            pool: pool,
            seen: seen,
          );
        }
        expandedOnline = addedOnline > 0;
      }
      if (pool.isEmpty && !settings.lowPower) {
        state = state.copyWith(
          busy: false,
          error:
              'Не удалось собрать треки: медиатека пуста и каталог недоступен. '
              'Добавьте музыку через «Сканировать папку» или проверьте сеть.',
        );
        return;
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
      state = state.copyWith(
        plan: plan,
        candidates: pool,
        busy: false,
        info: expandedOnline && local.isEmpty
            ? 'Подборка собрана из онлайн-каталога — полные версии треков подбираются '
                  'автоматически (Muzofond, SoundCloud, JioSaavn).'
            : null,
      );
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

  /// Generates up to [limit] continuation tracks for Smart Autoplay seeded by the current
  /// track's artist/title. Uses the persisted wave config, taste profile, bans and history;
  /// expands online candidates only when Eco/Travel (low power) is off. Never mutates plan state.
  Future<List<rust.CanonicalTrack>> autoplayContinuation({
    required String artist,
    required String title,
    int limit = 20,
  }) async {
    final safeLimit = limit.clamp(1, 20);
    await refresh();
    final settings = ref.read(appSettingsProvider);
    final pool = <rust.CanonicalTrack>[...state.candidates];
    final seen = {for (final t in pool) _dedupeKey(t.title, t.artists)};
    if (!settings.lowPower) {
      final (mode, proxy) = _route();
      final seeds = <String>{
        if (artist.trim().isNotEmpty) artist.trim(),
        if (artist.trim().isNotEmpty && title.trim().isNotEmpty)
          '${artist.trim()} ${title.trim()}',
      }.take(2).toList();
      if (seeds.isNotEmpty) {
        final responses = await Future.wait([
          for (final query in seeds)
            _bridge
                .catalogSearch(
                  query: query,
                  limit: 12,
                  mode: mode,
                  socksPort: proxy,
                  includeYtm: true,
                )
                .then<({String query, rust.CatalogSearchResponse response})>(
                  (response) => (query: query, response: response),
                )
                .catchError(
                  (_) => (query: query, response: _emptyCatalogResponse()),
                ),
        ]);
        for (final entry in responses) {
          for (final track in entry.response.tracks) {
            if (track.title.trim().isEmpty) continue;
            if (track.title.trim().toLowerCase() == entry.query.toLowerCase()) {
              continue;
            }
            if (seen.add(_dedupeKey(track.title, track.artists))) {
              pool.add(track);
            }
          }
        }
      }
    }
    if (pool.isEmpty) return const [];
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
    return plan.tracks
        .where((track) => track.title.trim().isNotEmpty)
        .take(safeLimit)
        .toList();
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

  /// Message shown whenever Deezer needs a (new) account login.
  static const deezerLoginHint =
      'Deezer: войдите в аккаунт в настройках источников';

  /// Strips Rust/FRB exception wrappers so the UI shows the human-readable message.
  static String _decodeError(Object error) {
    var message = error.toString().trim();
    var changed = true;
    while (changed) {
      changed = false;
      for (final prefix in const [
        'AnyhowException:',
        'Exception:',
        'StateError:',
        'Bad state:',
        'FormatException:',
      ]) {
        if (message.startsWith(prefix)) {
          message = message.substring(prefix.length).trim();
          changed = true;
        }
      }
      if (message.startsWith('AnyhowException(') && message.endsWith(')')) {
        message = message
            .substring('AnyhowException('.length, message.length - 1)
            .trim();
        changed = true;
      }
    }
    return message.isEmpty ? 'неизвестная ошибка' : message;
  }

  /// Maps a Flow tuner failure to a Russian message; auth failures point to Settings.
  static String describeFlowTunerError(Object error) {
    final message = _decodeError(error);
    final lower = message.toLowerCase();
    if (lower.contains('unauthorized') ||
        lower.contains('unauthorised') ||
        lower.contains('not logged') ||
        lower.contains('not authenticated') ||
        lower.contains('authentication') ||
        lower.contains('войдите в аккаунт') ||
        lower.contains('не авториз') ||
        lower.contains('invalid arl')) {
      return deezerLoginHint;
    }
    return 'Тюнеры Flow: $message';
  }

  /// Loads the Deezer Flow tuner list for the logged-in account
  /// (`deezerFlowTunersJson`). Failures are reported through
  /// [WaveState.flowTunersError] and never block starting the default Flow.
  Future<void> loadFlowTuners() async {
    if (_flowTunersLoading) return;
    _flowTunersLoading = true;
    _flowTunersError = null;
    state = state.copyWith(flowTunersLoading: true, clearFlowTunersError: true);
    try {
      final (mode, proxy) = _route();
      final raw = await _bridge.deezerFlowTunersJson(
        mode: mode,
        socksPort: proxy,
      );
      final tuners = WaveFlowTuner.parseList(raw);
      _flowTuners = tuners;
      _flowTunersLoading = false;
      _flowTunersLoaded = true;
      _flowTunersError = null;
      state = state.copyWith(
        flowTuners: tuners,
        flowTunersLoading: false,
        flowTunersLoaded: true,
        clearFlowTunersError: true,
      );
    } catch (error) {
      _flowTuners = const [];
      _flowTunersLoading = false;
      _flowTunersLoaded = false;
      _flowTunersError = describeFlowTunerError(error);
      state = state.copyWith(
        flowTuners: const [],
        flowTunersLoading: false,
        flowTunersLoaded: false,
        flowTunersError: _flowTunersError,
      );
    }
  }

  /// Persists the selected Deezer Flow tuner id (`''` = default Flow).
  Future<void> selectFlowTuner(String tunerId) =>
      ref.read(appSettingsProvider.notifier).setDeezerFlowTuner(tunerId.trim());

  /// Returns the tuner id to send to `deezerFlowTracksWithTuner`, or `null` for the
  /// default Flow. A failed tuner-list load or an unknown saved id falls back to `null`.
  String? _selectedFlowTuner() {
    final selected = ref.read(appSettingsProvider).deezerFlowTuner.trim();
    if (selected.isEmpty) return null;
    if (_flowTunersError != null) return null;
    if (!_flowTunersLoaded) return selected;
    return _flowTuners.any((tuner) => tuner.id == selected) ? selected : null;
  }

  String? _flowTunerTitle(String tunerId) {
    for (final tuner in _flowTuners) {
      if (tuner.id == tunerId) return tuner.title;
    }
    return null;
  }

  /// Loads personalized Deezer Flow tracks (requires a logged-in Deezer account)
  /// with the persisted Flow tuner and starts playback of the returned queue.
  Future<void> playDeezerFlow() async {
    if (state.busy) return;
    state = state.copyWith(busy: true, error: null, info: null);
    try {
      if (!ref.read(sourcesControllerProvider).deezerLoggedIn) {
        await ref.read(sourcesControllerProvider.notifier).refreshStatus();
      }
      if (!ref.read(sourcesControllerProvider).deezerLoggedIn) {
        throw StateError(deezerLoginHint);
      }
      final tuner = _selectedFlowTuner();
      final (mode, proxy) = _route();
      final tracks = await _bridge.deezerFlowTracksWithTuner(
        limit: 25,
        tuner: tuner,
        mode: mode,
        socksPort: proxy,
      );
      if (tracks.isEmpty) {
        throw StateError(
          'Deezer Flow не вернул треки (проверьте ARL в настройках источников)',
        );
      }
      final title = tuner == null ? null : _flowTunerTitle(tuner);
      playTracks(tracks, context: 'flow');
      state = state.copyWith(
        busy: false,
        info:
            'Flow Deezer${title == null ? '' : ' · $title'}: '
            '${tracks.length} треков',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: _decodeError(error));
    }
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
      await reloadBans();
    } catch (error) {
      state = state.copyWith(error: '$error');
    }
  }

  Future<void> unban(String composite) async {
    final sep = composite.indexOf(':');
    if (sep <= 0) return;
    await removeBan(composite.substring(0, sep), composite.substring(sep + 1));
  }

  /// Removes one ban row by type/key and refreshes the wave plan.
  Future<void> removeBan(String type, String key) async {
    try {
      final db = ref.read(appDatabaseProvider);
      await db.removeBan(type, key);
      await reloadBans();
    } catch (error) {
      state = state.copyWith(error: '$error');
    }
  }

  /// Reloads the persisted ban list and re-filters the current plan so banned items
  /// disappear immediately (without re-querying online catalogs).
  Future<void> reloadBans() async {
    try {
      final db = ref.read(appDatabaseProvider);
      final bans = await db.bannedWaveKeys();
      final entries = await db.banEntries();
      var next = state.copyWith(bans: bans, banEntries: entries);
      final plan = next.plan;
      if (plan != null && next.candidates.isNotEmpty) {
        try {
          final regenerated = _bridge.waveGenerate(
            config: next.config,
            candidates: next.candidates,
            profile: rust.TasteProfile(
              weights: next.weights,
              updatedAtMs: DateTime.now().millisecondsSinceEpoch,
            ),
            history: next.history,
            bannedKeys: bans,
            nowMs: DateTime.now().millisecondsSinceEpoch,
          );
          next = next.copyWith(plan: regenerated);
        } catch (error) {
          debugPrint(
            'OmniMusic: wave re-filter after ban skipped (${error.runtimeType})',
          );
        }
      }
      state = next;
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
      final raw = playlist.smartRulesJson ?? '';
      if (isRulesetV1Json(raw)) {
        final ruleset = SmartRuleset.tryDecodeStrict(raw);
        final result = ruleset == null
            ? const <rust.CanonicalTrack>[]
            : await _evaluateV1SmartPlaylist(db, ruleset);
        state = state.copyWith(
          smartResults: {...state.smartResults, playlist.id: result},
        );
        return;
      }
      final featuresMap = await db.trackFeatures();
      final ids = featuresMap.keys.toList();
      final features = [for (final id in ids) featuresMap[id]!];
      final result = _bridge.smartPlaylistFilter(
        tracks: state.candidates,
        rulesJson: raw.isEmpty ? '{}' : raw,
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

  Future<List<rust.CanonicalTrack>> _evaluateV1SmartPlaylist(
    AppDatabase db,
    SmartRuleset ruleset,
  ) async {
    if (ruleset.rules.isEmpty || ruleset.validate().isNotEmpty) {
      return const [];
    }
    final features = await db.trackFeatures();
    final favorites = (await db.favoriteTrackIds()).toSet();
    final now = DateTime.now().millisecondsSinceEpoch;
    final cutoff = now - kPlayedRecentlyWindowDays * 86400000;
    final playedRecently = <String>{
      for (final event in state.history)
        if (event.trackId.isNotEmpty && event.startedAtMs >= cutoff)
          event.trackId,
    };
    final context = SmartEvaluationContext(
      tracks: state.candidates,
      features: features,
      favoriteIds: favorites,
      playedRecentlyIds: playedRecently,
    );
    return context.evaluate(ruleset);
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
