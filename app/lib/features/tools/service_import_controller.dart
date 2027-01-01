import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
import '../../core/database/app_database.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../vpn/vpn_controller.dart';
import 'tools_controller.dart';

/// Human-readable service name used by the import and RSS tools.
String serviceImportLabel(String service) => switch (service) {
  'spotify' => 'Spotify',
  'apple_music' => 'Apple Music',
  'deezer' => 'Deezer',
  'tidal' => 'Tidal',
  'amazon_music' => 'Amazon Music',
  _ => service,
};

/// Human-readable link kind (`playlist`, `album`, `track`, …).
String serviceKindLabel(String kind) => switch (kind) {
  'playlist' => 'плейлист',
  'album' => 'альбом',
  'track' => 'трек',
  'artist' => 'исполнитель',
  'redirect' => 'ссылка',
  _ => kind,
};

/// Parsed result of `CoreBridge.detectServiceLinkJson`.
class ServiceLinkInfo {
  const ServiceLinkInfo({
    required this.service,
    required this.kind,
    required this.id,
    this.storefront,
  });

  final String service;
  final String kind;
  final String id;
  final String? storefront;

  /// Parses the bridge JSON contract; returns `null` for anything unsupported.
  static ServiceLinkInfo? tryParse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final service = decoded['service']?.toString().trim() ?? '';
      final kind = decoded['kind']?.toString().trim() ?? '';
      final id = decoded['id']?.toString().trim() ?? '';
      if (service.isEmpty || kind.isEmpty || id.isEmpty) return null;
      final storefrontRaw = decoded['storefront']?.toString().trim();
      return ServiceLinkInfo(
        service: service,
        kind: kind,
        id: id,
        storefront: storefrontRaw == null || storefrontRaw.isEmpty
            ? null
            : storefrontRaw,
      );
    } on FormatException {
      return null;
    }
  }

  String get serviceLabel => serviceImportLabel(service);

  String get kindLabel => serviceKindLabel(kind);

  String get summary {
    final store = storefront == null ? '' : ' · ${storefront!}';
    return '$serviceLabel · $kindLabel$store';
  }
}

/// State of the external-service import and YouTube RSS tools.
class ServiceImportState {
  const ServiceImportState({
    this.detectedLink,
    this.detectHint,
    this.importing = false,
    this.importResult,
    this.importPlaylistId,
    this.importPlaylistName,
    this.importInfo,
    this.importError,
    this.rssLoading = false,
    this.rssSaving = false,
    this.rssFetched = false,
    this.rssTracks = const [],
    this.rssChannelName,
    this.rssPlaylistId,
    this.rssInfo,
    this.rssError,
  });

  final ServiceLinkInfo? detectedLink;

  /// Hint shown when a non-empty link is not recognized by the bridge.
  final String? detectHint;
  final bool importing;
  final rust.ServicePlaylistImport? importResult;
  final String? importPlaylistId;
  final String? importPlaylistName;
  final String? importInfo;
  final String? importError;
  final bool rssLoading;
  final bool rssSaving;
  final bool rssFetched;
  final List<rust.CanonicalTrack> rssTracks;
  final String? rssChannelName;
  final String? rssPlaylistId;
  final String? rssInfo;
  final String? rssError;

  bool get busy => importing || rssLoading || rssSaving;

  ServiceImportState copyWith({
    ServiceLinkInfo? detectedLink,
    bool clearDetectedLink = false,
    String? detectHint,
    bool clearDetectHint = false,
    bool? importing,
    rust.ServicePlaylistImport? importResult,
    bool clearImportResult = false,
    String? importPlaylistId,
    String? importPlaylistName,
    bool clearImportPlaylist = false,
    String? importInfo,
    bool clearImportInfo = false,
    String? importError,
    bool clearImportError = false,
    bool? rssLoading,
    bool? rssSaving,
    bool? rssFetched,
    List<rust.CanonicalTrack>? rssTracks,
    bool clearRss = false,
    String? rssChannelName,
    String? rssPlaylistId,
    bool clearRssPlaylist = false,
    String? rssInfo,
    bool clearRssInfo = false,
    String? rssError,
    bool clearRssError = false,
  }) => ServiceImportState(
    detectedLink: clearDetectedLink
        ? null
        : (detectedLink ?? this.detectedLink),
    detectHint: clearDetectHint ? null : (detectHint ?? this.detectHint),
    importing: importing ?? this.importing,
    importResult: clearImportResult
        ? null
        : (importResult ?? this.importResult),
    importPlaylistId: clearImportPlaylist
        ? null
        : (importPlaylistId ?? this.importPlaylistId),
    importPlaylistName: clearImportPlaylist
        ? null
        : (importPlaylistName ?? this.importPlaylistName),
    importInfo: clearImportInfo ? null : (importInfo ?? this.importInfo),
    importError: clearImportError ? null : (importError ?? this.importError),
    rssLoading: rssLoading ?? this.rssLoading,
    rssSaving: rssSaving ?? this.rssSaving,
    rssFetched: rssFetched ?? this.rssFetched,
    rssTracks: clearRss ? const [] : (rssTracks ?? this.rssTracks),
    rssChannelName: clearRss ? null : (rssChannelName ?? this.rssChannelName),
    rssPlaylistId: clearRss || clearRssPlaylist
        ? null
        : (rssPlaylistId ?? this.rssPlaylistId),
    rssInfo: clearRssInfo ? null : (rssInfo ?? this.rssInfo),
    rssError: clearRssError ? null : (rssError ?? this.rssError),
  );
}

/// Imports public Spotify/Apple Music/Deezer/Tidal/Amazon Music playlists and YouTube RSS feeds
/// into the local library. Re-imports reuse existing tracks (matched by remote source hints) and
/// never duplicate tracks inside a playlist.
class ServiceImportController extends Notifier<ServiceImportState> {
  late CoreBridge _bridge;

  @override
  ServiceImportState build() {
    _bridge = ref.watch(coreBridgeProvider);
    return const ServiceImportState();
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
    return (
      proxyPort == null ? rust.VpnMode.directOnly : rust.VpnMode.auto,
      proxyPort,
    );
  }

  /// Detects the service for [input] synchronously (no network) and updates the UI chip/hint.
  void detectServiceLink(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      state = state.copyWith(clearDetectedLink: true, clearDetectHint: true);
      return;
    }
    final link = ServiceLinkInfo.tryParse(
      _bridge.detectServiceLinkJson(input: trimmed),
    );
    if (link == null) {
      state = state.copyWith(
        clearDetectedLink: true,
        detectHint: 'Ссылка не распознана. Поддерживаются Spotify, Apple Music, Deezer, Tidal и Amazon Music.',
      );
      return;
    }
    state = state.copyWith(detectedLink: link, clearDetectHint: true);
  }

  /// Imports a playlist/album/track link and stores all tracks in a local playlist.
  Future<void> importService(String input) async {
    if (state.importing) return;
    final link = input.trim();
    if (link.isEmpty) {
      state = state.copyWith(
        importError: 'Импорт: вставьте ссылку на плейлист или трек',
        clearImportInfo: true,
      );
      return;
    }
    state = state.copyWith(
      importing: true,
      clearImportError: true,
      clearImportInfo: true,
      clearImportResult: true,
      clearImportPlaylist: true,
    );
    try {
      final (mode, proxyPort) = _route();
      final imported = await _bridge.importServicePlaylist(
        input: link,
        limit: 100,
        mode: mode,
        socksPort: proxyPort,
      );
      if (imported.tracks.isEmpty) {
        state = state.copyWith(
          importing: false,
          importResult: imported,
          importError: 'Импорт: в источнике нет треков',
        );
        return;
      }
      final db = ref.read(appDatabaseProvider);
      final name = _importPlaylistName(imported);
      final playlistId = await _ensurePlaylist(
        db,
        name: name,
        description: _importDescription(imported),
      );
      final resolved = await _resolveTracks(db, imported.tracks);
      if (resolved.isEmpty) {
        state = state.copyWith(
          importing: false,
          importResult: imported,
          importPlaylistId: playlistId,
          importPlaylistName: name,
          importError: 'Импорт: в источнике нет треков',
        );
        return;
      }
      await _fillPlaylist(db, playlistId, resolved);
      state = state.copyWith(
        importing: false,
        importResult: imported,
        importPlaylistId: playlistId,
        importPlaylistName: name,
        importInfo: 'Импортировано ${resolved.length} треков',
        clearImportError: true,
      );
      await ref.read(toolsControllerProvider.notifier).loadPlaylists();
    } catch (error) {
      state = state.copyWith(
        importing: false,
        importError: formatBridgeError(error, 'Импорт'),
      );
    }
  }

  /// Fetches the latest uploads of a YouTube channel Atom feed.
  Future<void> fetchYoutubeRss(String input, {int limit = 30}) async {
    if (state.rssLoading) return;
    final channel = input.trim();
    if (channel.isEmpty) {
      state = state.copyWith(
        rssError: 'YouTube RSS: укажите @handle, ссылку на канал или UC-ID',
        clearRssInfo: true,
      );
      return;
    }
    state = state.copyWith(
      rssLoading: true,
      rssFetched: false,
      clearRss: true,
      clearRssInfo: true,
      clearRssError: true,
      clearRssPlaylist: true,
    );
    try {
      final (mode, proxyPort) = _route();
      final tracks = await _bridge.youtubeRssFetch(
        input: channel,
        limit: limit,
        mode: mode,
        socksPort: proxyPort,
      );
      if (tracks.isEmpty) {
        state = state.copyWith(
          rssLoading: false,
          rssFetched: true,
          rssTracks: const [],
        );
        return;
      }
      final channelName =
          _channelTitleFromTracks(tracks) ?? youtubeChannelLabel(channel);
      state = state.copyWith(
        rssLoading: false,
        rssFetched: true,
        rssTracks: tracks,
        rssChannelName: channelName,
        rssInfo: 'Последних видео: ${tracks.length}',
      );
    } catch (error) {
      state = state.copyWith(
        rssLoading: false,
        rssFetched: true,
        rssError: formatBridgeError(error, 'YouTube RSS'),
      );
    }
  }

  /// Saves the loaded RSS videos into the local playlist `YouTube: <канал>`.
  Future<void> saveYoutubeRssPlaylist() async {
    if (state.rssSaving) return;
    final tracks = state.rssTracks;
    if (tracks.isEmpty) {
      state = state.copyWith(
        rssError: 'YouTube RSS: сначала загрузите видео канала',
        clearRssInfo: true,
      );
      return;
    }
    state = state.copyWith(
      rssSaving: true,
      clearRssError: true,
      clearRssInfo: true,
      clearRssPlaylist: true,
    );
    try {
      final label = state.rssChannelName?.trim();
      final channel = label == null || label.isEmpty ? 'канал' : label;
      final name = 'YouTube: $channel';
      final db = ref.read(appDatabaseProvider);
      final playlistId = await _ensurePlaylist(
        db,
        name: name,
        description: 'Последние видео YouTube-канала',
      );
      final resolved = await _resolveTracks(db, tracks);
      await _fillPlaylist(db, playlistId, resolved);
      state = state.copyWith(
        rssSaving: false,
        rssPlaylistId: playlistId,
        rssInfo: 'Сохранено в плейлист «$name»: ${resolved.length} треков',
        clearRssError: true,
      );
      await ref.read(toolsControllerProvider.notifier).loadPlaylists();
    } catch (error) {
      state = state.copyWith(
        rssSaving: false,
        rssError: formatBridgeError(error, 'YouTube RSS'),
      );
    }
  }

  /// Normalizes bridge errors to a single `<prefix>: <message>` line.
  static String formatBridgeError(Object error, String prefix) {
    var text = error.toString().trim();
    if (error is PlatformException && error.message != null) {
      final message = error.message!.trim();
      if (message.isNotEmpty) text = message;
    }
    final marker = text.indexOf('$prefix:');
    if (marker >= 0) {
      text = text.substring(marker).trim();
      if (text.endsWith(')')) {
        text = text.substring(0, text.length - 1).trim();
      }
      return text;
    }
    text = text
        .replaceFirst(
          RegExp(r'^(Exception|PlatformException|AnyhowException)\s*[:(]?\s*'),
          '',
        )
        .trim();
    if (text.endsWith(')')) {
      text = text.substring(0, text.length - 1).trim();
    }
    return text.isEmpty ? prefix : '$prefix: $text';
  }

  /// Derives the local playlist name: the imported title, or a service-based fallback.
  static String _importPlaylistName(rust.ServicePlaylistImport imported) {
    final raw = imported.name.trim();
    if (raw.isNotEmpty) return raw;
    final label = serviceImportLabel(imported.service);
    final id = imported.id.trim();
    return id.isEmpty ? '$label: импорт' : '$label: импорт $id';
  }

  static String? _importDescription(rust.ServicePlaylistImport imported) {
    final parts = <String>[
      'Импорт: ${serviceImportLabel(imported.service)}',
      if (imported.kind.trim().isNotEmpty) imported.kind.trim(),
      if (imported.owner?.trim().isNotEmpty ?? false)
        'автор: ${imported.owner!.trim()}',
      if (imported.description?.trim().isNotEmpty ?? false)
        imported.description!.trim(),
    ];
    return parts.join(' · ');
  }

  static String? _channelTitleFromTracks(List<rust.CanonicalTrack> tracks) {
    for (final track in tracks) {
      final album = track.album?.trim();
      if (album != null && album.isNotEmpty) return album;
    }
    return null;
  }

  /// Best-effort channel label when the feed did not provide a channel title.
  static String youtubeChannelLabel(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return 'канал';
    if (trimmed.startsWith('@')) return trimmed;
    if (trimmed.startsWith('UC') && trimmed.length == 24) return trimmed;
    final withScheme =
        trimmed.startsWith('http://') || trimmed.startsWith('https://')
        ? trimmed
        : 'https://$trimmed';
    final uri = Uri.tryParse(withScheme);
    if (uri != null && uri.host.toLowerCase().contains('youtube.com')) {
      final segments = uri.pathSegments
          .where((part) => part.isNotEmpty)
          .toList();
      if (segments.isNotEmpty) {
        final first = segments.first;
        if (first.startsWith('@')) return first;
        if ((first == 'channel' || first == 'c' || first == 'user') &&
            segments.length > 1) {
          return segments[1];
        }
      }
    }
    return trimmed;
  }

  /// Removes exact duplicates (same id or same normalized artist/title) from one import batch.
  static List<rust.CanonicalTrack> dedupeTracks(
    List<rust.CanonicalTrack> tracks,
  ) {
    final ids = <String>{};
    final keys = <String>{};
    final result = <rust.CanonicalTrack>[];
    for (final track in tracks) {
      final key = _trackDedupKey(track);
      if (!ids.add(track.id) || !keys.add(key)) continue;
      result.add(track);
    }
    return result;
  }

  static String _trackDedupKey(rust.CanonicalTrack track) {
    final artists = track.artists
        .map((artist) => artist.trim().toLowerCase())
        .join('|');
    return '$artists::${track.title.trim().toLowerCase()}';
  }

  static String _hintKey(String source, String remoteId) => '$source:$remoteId';

  /// Resolves imported tracks to existing library rows (by remote source hints) and upserts them.
  ///
  /// Tracks are matched by `track_sources(source_id, remote_id)` first, so re-importing a playlist
  /// returns the same canonical IDs even when the bridge minted fresh UUIDs for the same remote
  /// items. Existing metadata/hints are merged instead of duplicated.
  Future<List<rust.CanonicalTrack>> _resolveTracks(
    AppDatabase db,
    List<rust.CanonicalTrack> tracks,
  ) async {
    final resolved = <rust.CanonicalTrack>[];
    final usedIds = <String>{};
    final hintToId = <String, String>{};
    for (final track in dedupeTracks(tracks)) {
      final hints = track.sourceHints.entries
          .where((entry) => entry.key.isNotEmpty && entry.value.isNotEmpty)
          .toList();
      var seenHint = false;
      for (final entry in hints) {
        if (hintToId.containsKey(_hintKey(entry.key, entry.value))) {
          seenHint = true;
          break;
        }
      }
      if (seenHint) continue;
      final existingId = await _findExistingTrackId(db, track);
      final candidate = existingId == null || existingId == track.id
          ? track
          : await _reuseExisting(db, track, existingId);
      if (!usedIds.add(candidate.id)) continue;
      for (final entry in candidate.sourceHints.entries) {
        if (entry.key.isEmpty || entry.value.isEmpty) continue;
        hintToId[_hintKey(entry.key, entry.value)] = candidate.id;
      }
      resolved.add(candidate);
    }
    if (resolved.isNotEmpty) {
      await db.upsertTracks(resolved);
    }
    return resolved;
  }

  /// Finds a library track that already owns one of the imported track's remote IDs.
  Future<String?> _findExistingTrackId(
    AppDatabase db,
    rust.CanonicalTrack track,
  ) async {
    for (final entry in track.sourceHints.entries) {
      if (entry.key.isEmpty || entry.value.isEmpty) continue;
      final rows = await db
          .customSelect(
            'SELECT ts.track_id FROM track_sources ts '
            'JOIN tracks t ON t.id = ts.track_id '
            'WHERE ts.source_id = ? AND ts.remote_id = ? LIMIT 1',
            variables: [
              Variable<String>(entry.key),
              Variable<String>(entry.value),
            ],
          )
          .get();
      if (rows.isNotEmpty) return rows.first.read<String>('track_id');
    }
    final existing = await db.tracksByIds([track.id]);
    if (existing.isNotEmpty) return track.id;
    return null;
  }

  /// Rebuilds [track] under the existing row id, preserving local/cached fields and extra hints.
  Future<rust.CanonicalTrack> _reuseExisting(
    AppDatabase db,
    rust.CanonicalTrack track,
    String existingId,
  ) async {
    final existing = await db.tracksByIds([existingId]);
    if (existing.isEmpty) return track;
    final previous = existing.first;
    return rust.CanonicalTrack(
      id: existingId,
      title: track.title,
      artists: track.artists,
      album: track.album ?? previous.album,
      year: track.year ?? previous.year,
      trackNumber: track.trackNumber ?? previous.trackNumber,
      durationMs: track.durationMs > BigInt.zero
          ? track.durationMs
          : previous.durationMs,
      isrc: track.isrc ?? previous.isrc,
      isExplicit: track.isExplicit,
      hasCleanVersion: track.hasCleanVersion,
      coverUrl: track.coverUrl ?? previous.coverUrl,
      localCoverPath: track.localCoverPath ?? previous.localCoverPath,
      localPath: track.localPath ?? previous.localPath,
      cacheStatus: track.cacheStatus == rust.CacheStatus.none
          ? previous.cacheStatus
          : track.cacheStatus,
      bitrateKbps: track.bitrateKbps ?? previous.bitrateKbps,
      container: track.container ?? previous.container,
      codec: track.codec ?? previous.codec,
      addedAtMs: track.addedAtMs,
      sourceHints: {...previous.sourceHints, ...track.sourceHints},
      cue: track.cue ?? previous.cue,
    );
  }

  /// Reuses a local playlist with the same name or creates a new one.
  Future<String> _ensurePlaylist(
    AppDatabase db, {
    required String name,
    String? description,
  }) async {
    final playlists = await db.playlists();
    for (final playlist in playlists) {
      if (!playlist.isSmart && playlist.name == name) return playlist.id;
    }
    return db.createPlaylist(name: name, description: description);
  }

  Future<void> _fillPlaylist(
    AppDatabase db,
    String playlistId,
    List<rust.CanonicalTrack> tracks,
  ) async {
    for (final track in tracks) {
      await db.addTrackToPlaylist(playlistId, track.id);
    }
  }
}

final serviceImportControllerProvider =
    NotifierProvider<ServiceImportController, ServiceImportState>(
      ServiceImportController.new,
    );
