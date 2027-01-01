import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
import '../../core/database/app_database.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../core/secret_store.dart';
import '../../src/rust/api.dart' as rust;
import '../vpn/vpn_controller.dart';
import 'web_login_page.dart';

/// Secret keys for optional streaming accounts (stored only in secure storage).
class AccountSecretKeys {
  const AccountSecretKeys._();

  static const spotifySpDc = 'spotify.sp_dc';
  static const spotifySpKey = 'spotify.sp_key';
  static const youtubeCookie = 'youtube.cookie';
}

/// Summary of one remote playlist (Deezer, Spotify or YouTube Music library).
class RemotePlaylist {
  const RemotePlaylist({
    required this.id,
    required this.name,
    this.description,
    this.trackCount,
    this.owner,
  });

  final String id;
  final String name;
  final String? description;
  final int? trackCount;
  final String? owner;

  /// Human-readable subtitle used by the settings lists.
  String get subtitle => subtitleWith((count) => '$count трек.');

  /// Localized variant of [subtitle]: [tracksLabel] renders the track count segment
  /// (`context.trArgs('{0} трек.', [count])`), everything else stays as provided.
  String subtitleWith(String Function(int count) tracksLabel) {
    final parts = <String>[
      if (trackCount != null) tracksLabel(trackCount!),
      if ((owner ?? '').isNotEmpty) owner!,
      if ((description ?? '').isNotEmpty) description!,
    ];
    return parts.isEmpty ? id : parts.join(' · ');
  }
}

/// Parsed `accountsStatusJson()` payload (`spotify` + `youtube` sections).
class AccountsStatus {
  const AccountsStatus({
    this.spotifyConfigured = false,
    this.spotifyDisplayName,
    this.spotifyUserId,
    this.spotifyError,
    this.youtubeConfigured = false,
    this.youtubeName,
    this.youtubePhotoUrl,
    this.youtubeError,
  });

  final bool spotifyConfigured;
  final String? spotifyDisplayName;
  final String? spotifyUserId;
  final String? spotifyError;

  final bool youtubeConfigured;
  final String? youtubeName;
  final String? youtubePhotoUrl;
  final String? youtubeError;

  /// Parses the status JSON. Malformed payloads yield an empty (signed-out) status.
  static AccountsStatus parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const AccountsStatus();
    Object? decoded;
    var decodedOk = true;
    try {
      decoded = jsonDecode(trimmed);
    } catch (error) {
      debugPrint(
        'OmniMusic: accounts status JSON skipped (${error.runtimeType})',
      );
      decodedOk = false;
    }
    if (!decodedOk || decoded is! Map) return const AccountsStatus();
    final spotify = _mapOf(decoded['spotify']);
    final youtube = _mapOf(decoded['youtube']);
    return AccountsStatus(
      spotifyConfigured: spotify?['configured'] == true,
      spotifyDisplayName: _textOf(spotify?['display_name']),
      spotifyUserId: _textOf(spotify?['user_id']),
      spotifyError: _textOf(spotify?['error']),
      youtubeConfigured: youtube?['configured'] == true,
      youtubeName: _textOf(youtube?['name']),
      youtubePhotoUrl: _textOf(youtube?['photo_url']),
      youtubeError: _textOf(youtube?['error']),
    );
  }
}

/// Parses the playlist JSON arrays returned by `*PlaylistsJson` bridge methods.
///
/// Deezer playlists use `title`, Spotify/YouTube playlists use `name`; all entries carry an
/// `id` plus optional `track_count`, `owner` and `description`.
List<RemotePlaylist> parseRemotePlaylists(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return const [];
  Object? decoded;
  var decodedOk = true;
  try {
    decoded = jsonDecode(trimmed);
  } catch (error) {
    debugPrint(
      'OmniMusic: account playlists JSON skipped (${error.runtimeType})',
    );
    decodedOk = false;
  }
  if (!decodedOk || decoded is! List) return const [];
  final out = <RemotePlaylist>[];
  final seen = <String>{};
  for (final item in decoded) {
    final map = _mapOf(item);
    if (map == null) continue;
    final id = _textOf(map['id']);
    if (id == null) continue;
    final name = _textOf(map['name']) ?? _textOf(map['title']) ?? id;
    if (!seen.add(id)) continue;
    out.add(
      RemotePlaylist(
        id: id,
        name: name,
        description: _textOf(map['description']),
        trackCount: _intOf(map['track_count']),
        owner: _textOf(map['owner']),
      ),
    );
  }
  return out;
}

class AccountsState {
  const AccountsState({
    this.loaded = false,
    this.busy = false,
    this.error,
    this.info,
    this.status = const AccountsStatus(),
    this.spotifyEmail,
    this.spotifyImageUrl,
    this.deezerPlaylists = const [],
    this.spotifyPlaylists = const [],
    this.youtubePlaylists = const [],
    this.deezerFavoriteTracks = const [],
    this.deezerFavoriteLikedIds = const <String>{},
    this.spotifySavedTracks = const [],
    this.spotifySavedLikedIds = const <String>{},
    this.youtubeLikedTracks = const [],
    this.youtubeLikedIds = const <String>{},
  });

  final bool loaded;
  final bool busy;
  final String? error;
  final String? info;
  final AccountsStatus status;

  /// Extra profile fields fetched through `spotifyProfile`.
  final String? spotifyEmail;
  final String? spotifyImageUrl;

  final List<RemotePlaylist> deezerPlaylists;
  final List<RemotePlaylist> spotifyPlaylists;
  final List<RemotePlaylist> youtubePlaylists;

  final List<rust.CanonicalTrack> deezerFavoriteTracks;
  final Set<String> deezerFavoriteLikedIds;

  final List<rust.CanonicalTrack> spotifySavedTracks;
  final Set<String> spotifySavedLikedIds;

  final List<rust.CanonicalTrack> youtubeLikedTracks;
  final Set<String> youtubeLikedIds;

  AccountsState copyWith({
    bool? loaded,
    bool? busy,
    String? error,
    bool clearError = false,
    String? info,
    bool clearInfo = false,
    AccountsStatus? status,
    String? spotifyEmail,
    bool clearSpotifyEmail = false,
    String? spotifyImageUrl,
    bool clearSpotifyImageUrl = false,
    List<RemotePlaylist>? deezerPlaylists,
    List<RemotePlaylist>? spotifyPlaylists,
    List<RemotePlaylist>? youtubePlaylists,
    List<rust.CanonicalTrack>? deezerFavoriteTracks,
    Set<String>? deezerFavoriteLikedIds,
    List<rust.CanonicalTrack>? spotifySavedTracks,
    Set<String>? spotifySavedLikedIds,
    List<rust.CanonicalTrack>? youtubeLikedTracks,
    Set<String>? youtubeLikedIds,
  }) {
    return AccountsState(
      loaded: loaded ?? this.loaded,
      busy: busy ?? this.busy,
      error: clearError ? null : (error ?? this.error),
      info: clearInfo ? null : (info ?? this.info),
      status: status ?? this.status,
      spotifyEmail: clearSpotifyEmail
          ? null
          : (spotifyEmail ?? this.spotifyEmail),
      spotifyImageUrl: clearSpotifyImageUrl
          ? null
          : (spotifyImageUrl ?? this.spotifyImageUrl),
      deezerPlaylists: deezerPlaylists ?? this.deezerPlaylists,
      spotifyPlaylists: spotifyPlaylists ?? this.spotifyPlaylists,
      youtubePlaylists: youtubePlaylists ?? this.youtubePlaylists,
      deezerFavoriteTracks: deezerFavoriteTracks ?? this.deezerFavoriteTracks,
      deezerFavoriteLikedIds:
          deezerFavoriteLikedIds ?? this.deezerFavoriteLikedIds,
      spotifySavedTracks: spotifySavedTracks ?? this.spotifySavedTracks,
      spotifySavedLikedIds: spotifySavedLikedIds ?? this.spotifySavedLikedIds,
      youtubeLikedTracks: youtubeLikedTracks ?? this.youtubeLikedTracks,
      youtubeLikedIds: youtubeLikedIds ?? this.youtubeLikedIds,
    );
  }
}

/// Account centre controller: Spotify / YouTube Music credentials in secure storage,
/// Deezer library actions through the ARL session and local playlist imports.
class AccountsController extends Notifier<AccountsState> {
  late CoreBridge _bridge;
  late SecretStore _secrets;
  bool _loading = false;

  static final RegExp _whitespaceOrControl = RegExp(r'[\s\x00-\x1F\x7F]');

  @override
  AccountsState build() {
    _bridge = ref.watch(coreBridgeProvider);
    _secrets = ref.watch(secretStoreProvider);
    return const AccountsState();
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    if (vpn.isRunning) return (rust.VpnMode.auto, vpn.status.proxyPort);
    return (rust.VpnMode.directOnly, null);
  }

  /// Loads once; subsequent calls are no-ops while loaded or in flight.
  Future<void> ensureLoaded() async {
    if (state.loaded || _loading) return;
    await load();
  }

  /// Reads stored credentials, pushes them into the Rust runtime (empty strings for
  /// unset providers) and applies the resulting status.
  Future<void> load() async {
    if (_loading) return;
    _loading = true;
    state = state.copyWith(busy: true, clearError: true, clearInfo: true);
    try {
      final rawSpDc = await _readSecret(AccountSecretKeys.spotifySpDc);
      final rawSpKey = await _readSecret(AccountSecretKeys.spotifySpKey);
      final rawYoutube = await _readSecret(AccountSecretKeys.youtubeCookie);
      final warnings = <String>[];
      final spDc = _sanitizeToken(rawSpDc, 'Spotify sp_dc', warnings);
      final spKey = _sanitizeToken(rawSpKey, 'Spotify sp_key', warnings);
      final youtubeCookie = _sanitizeCookie(
        rawYoutube,
        'YouTube cookie',
        warnings,
      );
      String? configureError;
      try {
        await _bridge.accountsConfigure(
          spotifySpDc: spDc,
          spotifySpKey: spKey,
          youtubeCookie: youtubeCookie,
        );
      } catch (error) {
        debugPrint(
          'OmniMusic: accounts configure skipped (${error.runtimeType})',
        );
        configureError = 'Настройка аккаунтов: ${_decodeError(error)}';
      }
      _refreshStatus();
      state = state.copyWith(loaded: true, busy: false);
      final errors = <String>[?configureError, ...warnings];
      if (errors.isNotEmpty) {
        state = state.copyWith(error: errors.join('; '));
      }
    } catch (error) {
      debugPrint('OmniMusic: accounts load failed (${error.runtimeType})');
      state = state.copyWith(
        loaded: true,
        busy: false,
        error: 'Аккаунты: ${_decodeError(error)}',
      );
    } finally {
      _loading = false;
    }
  }

  /// Re-reads `accountsStatusJson()` without touching stored credentials.
  Future<void> refreshStatus() async {
    state = state.copyWith(clearError: true);
    _refreshStatus();
  }

  // ---- Spotify ---------------------------------------------------------------------------

  /// Validates the web-player cookie pair via `spotifyLogin` and persists it on success.
  Future<void> loginSpotify(String spDc, String spKey) async {
    if (state.busy) return;
    final cleanDc = spDc.trim();
    final cleanKey = spKey.trim();
    if (cleanDc.isEmpty) {
      state = state.copyWith(
        error: 'Spotify: укажите sp_dc cookie',
        clearInfo: true,
      );
      return;
    }
    if (_isUnsafeToken(cleanDc) || _isUnsafeToken(cleanKey)) {
      state = state.copyWith(
        error: 'Spotify: значение cookie содержит недопустимые символы',
        clearInfo: true,
      );
      return;
    }
    state = state.copyWith(busy: true, clearError: true, clearInfo: true);
    try {
      final (mode, socksPort) = _route();
      await _bridge.spotifyLogin(
        spDc: cleanDc,
        spKey: cleanKey,
        mode: mode,
        socksPort: socksPort,
      );
      await _secrets.write(AccountSecretKeys.spotifySpDc, cleanDc);
      if (cleanKey.isEmpty) {
        await _secrets.delete(AccountSecretKeys.spotifySpKey);
      } else {
        await _secrets.write(AccountSecretKeys.spotifySpKey, cleanKey);
      }
      _refreshStatus();
      state = state.copyWith(
        busy: false,
        info: state.error == null ? 'Spotify: вход выполнен' : null,
      );
    } catch (error) {
      debugPrint('OmniMusic: spotify login failed (${error.runtimeType})');
      _refreshStatus();
      state = state.copyWith(busy: false, error: _withPrefix('Spotify', error));
    }
  }

  /// WebView/manual login form entry point: returns an error text or `null` on success.
  Future<String?> loginSpotifyFromForm({
    required String spDc,
    required String spKey,
  }) async {
    if (state.busy) return 'Подождите: уже выполняется вход';
    await loginSpotify(spDc, spKey);
    final error = state.error;
    if (error != null && error.isNotEmpty) return error;
    return state.status.spotifyConfigured ? null : 'Spotify: вход не выполнен';
  }

  Future<void> logoutSpotify() async {
    if (state.busy) return;
    state = state.copyWith(busy: true, clearError: true, clearInfo: true);
    try {
      await _secrets.delete(AccountSecretKeys.spotifySpDc);
      await _secrets.delete(AccountSecretKeys.spotifySpKey);
      await _clearWebLoginCookies();
      _applyStatus(_bridge.spotifyLogout());
      state = state.copyWith(
        busy: false,
        clearSpotifyEmail: true,
        clearSpotifyImageUrl: true,
        spotifySavedTracks: const [],
        spotifySavedLikedIds: const <String>{},
        info: state.error == null ? 'Spotify: выход выполнен' : null,
      );
    } catch (error) {
      debugPrint('OmniMusic: spotify logout failed (${error.runtimeType})');
      state = state.copyWith(busy: false, error: _withPrefix('Spotify', error));
    }
  }

  /// Refreshes the cached Spotify profile through `spotifyProfile`.
  Future<void> refreshSpotifyProfile() => _perform('Профиль Spotify', () async {
    final (mode, socksPort) = _route();
    final raw = await _bridge.spotifyProfile(mode: mode, socksPort: socksPort);
    final profile = _mapOf(_decodeJson(raw));
    final displayName =
        _textOf(profile?['display_name']) ?? _textOf(profile?['name']);
    final email = _textOf(profile?['email']);
    final imageUrl = _textOf(profile?['image_url']);
    _refreshStatus();
    state = state.copyWith(
      spotifyEmail: email,
      clearSpotifyEmail: email == null,
      spotifyImageUrl: imageUrl,
      clearSpotifyImageUrl: imageUrl == null,
    );
    final parts = <String>[?displayName, ?email];
    return parts.isEmpty
        ? 'Spotify: профиль обновлён'
        : 'Spotify: ${parts.join(' · ')}';
  });

  /// Imports Spotify "Liked Songs" into a local playlist.
  Future<void> importSpotifySaved({int limit = 100}) =>
      _perform('Лайки Spotify', () async {
        final (mode, socksPort) = _route();
        final tracks = await _bridge.spotifySavedTracks(
          limit: limit,
          mode: mode,
          socksPort: socksPort,
        );
        if (tracks.isEmpty) {
          throw StateError('в аккаунте нет сохранённых треков');
        }
        await _importToLocalPlaylist(
          name: 'Лайки Spotify',
          description: 'Импорт из Spotify: ${tracks.length} треков',
          tracks: tracks,
        );
        state = state.copyWith(
          spotifySavedTracks: tracks,
          spotifySavedLikedIds: {
            for (final track in tracks) _spotifyTrackId(track),
          },
        );
        return 'Spotify: импортировано ${tracks.length} треков';
      });

  /// Loads the user's Spotify playlists (`spotifyPlaylistsJson`).
  Future<void> loadSpotifyPlaylists({int limit = 50}) =>
      _perform('Плейлисты Spotify', () async {
        final (mode, socksPort) = _route();
        final raw = await _bridge.spotifyPlaylistsJson(
          limit: limit,
          mode: mode,
          socksPort: socksPort,
        );
        final playlists = parseRemotePlaylists(raw);
        state = state.copyWith(spotifyPlaylists: playlists);
        if (playlists.isEmpty) return 'Spotify: плейлистов не найдено';
        return 'Spotify: плейлистов — ${playlists.length}';
      });

  /// Imports one Spotify playlist into the local library.
  Future<void> importSpotifyPlaylist({
    required String playlistId,
    required String name,
    int limit = 200,
  }) => _perform('Плейлист Spotify', () async {
    final cleanId = playlistId.trim();
    if (cleanId.isEmpty) throw StateError('выберите плейлист Spotify');
    final (mode, socksPort) = _route();
    final tracks = await _bridge.spotifyPlaylistTracks(
      playlistId: cleanId,
      limit: limit,
      mode: mode,
      socksPort: socksPort,
    );
    if (tracks.isEmpty) throw StateError('в плейлисте нет треков');
    final cleanName = name.trim().isEmpty ? 'Плейлист Spotify' : name.trim();
    await _importToLocalPlaylist(
      name: cleanName,
      description: 'Импорт из Spotify: ${tracks.length} треков',
      tracks: tracks,
    );
    return 'Spotify: «$cleanName» — импортировано ${tracks.length} треков';
  });

  /// Builds a "Рекомендации Spotify" playlist from local Spotify seeds.
  Future<void> loadSpotifyRecommendations({int limit = 50}) =>
      _perform('Рекомендации Spotify', () async {
        final seeds = await _spotifySeedIds();
        if (seeds.isEmpty) {
          throw StateError(
            'нет локальных треков Spotify для подбора — импортируйте лайки '
            'или плейлист Spotify',
          );
        }
        final (mode, socksPort) = _route();
        final tracks = await _bridge.spotifyRecommendations(
          seedTracks: seeds,
          seedArtists: const [],
          limit: limit,
          mode: mode,
          socksPort: socksPort,
        );
        if (tracks.isEmpty) {
          throw StateError('рекомендации не найдены');
        }
        await _importToLocalPlaylist(
          name: 'Рекомендации Spotify',
          description: 'Рекомендации Spotify: ${tracks.length} треков',
          tracks: tracks,
        );
        return 'Spotify: рекомендаций — ${tracks.length}';
      });

  /// Adds or removes a track from the Spotify saved library.
  Future<void> setSpotifySaved({
    required String trackId,
    required bool saved,
  }) => _perform(saved ? 'Лайк Spotify' : 'Снятие лайка Spotify', () async {
    final cleanId = trackId.trim();
    if (cleanId.isEmpty) throw StateError('не указан id трека');
    final (mode, socksPort) = _route();
    await _bridge.spotifySetSaved(
      trackId: cleanId,
      saved: saved,
      mode: mode,
      socksPort: socksPort,
    );
    final liked = {...state.spotifySavedLikedIds};
    if (saved) {
      liked.add(cleanId);
    } else {
      liked.remove(cleanId);
    }
    state = state.copyWith(spotifySavedLikedIds: liked);
    return saved
        ? 'Spotify: трек добавлен в избранное'
        : 'Spotify: трек убран из избранного';
  });

  // ---- YouTube Music ---------------------------------------------------------------------

  /// Validates the YouTube cookie header via `youtubeLogin` and persists it on success.
  Future<void> loginYoutube(String cookie) async {
    if (state.busy) return;
    final clean = cookie.trim();
    if (clean.isEmpty) {
      state = state.copyWith(
        error: 'YouTube: вставьте cookie из браузера',
        clearInfo: true,
      );
      return;
    }
    if (clean.contains('\n') ||
        clean.contains('\r') ||
        clean.length > 8192 ||
        !clean.contains('=')) {
      state = state.copyWith(
        error: 'YouTube: cookie должен быть одной строкой вида name=value; …',
        clearInfo: true,
      );
      return;
    }
    state = state.copyWith(busy: true, clearError: true, clearInfo: true);
    try {
      final (mode, socksPort) = _route();
      await _bridge.youtubeLogin(
        cookie: clean,
        mode: mode,
        socksPort: socksPort,
      );
      await _secrets.write(AccountSecretKeys.youtubeCookie, clean);
      _refreshStatus();
      state = state.copyWith(
        busy: false,
        info: state.error == null ? 'YouTube: вход выполнен' : null,
      );
    } catch (error) {
      debugPrint('OmniMusic: youtube login failed (${error.runtimeType})');
      _refreshStatus();
      state = state.copyWith(busy: false, error: _withPrefix('YouTube', error));
    }
  }

  /// WebView/manual login form entry point: returns an error text or `null` on success.
  Future<String?> loginYoutubeFromForm(String cookie) async {
    if (state.busy) return 'Подождите: уже выполняется вход';
    await loginYoutube(cookie);
    final error = state.error;
    if (error != null && error.isNotEmpty) return error;
    return state.status.youtubeConfigured ? null : 'YouTube: вход не выполнен';
  }

  Future<void> logoutYoutube() async {
    if (state.busy) return;
    state = state.copyWith(busy: true, clearError: true, clearInfo: true);
    try {
      await _secrets.delete(AccountSecretKeys.youtubeCookie);
      await _clearWebLoginCookies();
      _applyStatus(_bridge.youtubeLogout());
      state = state.copyWith(
        busy: false,
        youtubeLikedTracks: const [],
        youtubeLikedIds: const <String>{},
        info: state.error == null ? 'YouTube: выход выполнен' : null,
      );
    } catch (error) {
      debugPrint('OmniMusic: youtube logout failed (${error.runtimeType})');
      state = state.copyWith(busy: false, error: _withPrefix('YouTube', error));
    }
  }

  /// Refreshes the cached YouTube profile through `youtubeProfile`.
  Future<void> refreshYoutubeProfile() => _perform('Профиль YouTube', () async {
    final (mode, socksPort) = _route();
    final raw = await _bridge.youtubeProfile(mode: mode, socksPort: socksPort);
    final profile = _mapOf(_decodeJson(raw));
    final name = _textOf(profile?['name']);
    _refreshStatus();
    return name == null ? 'YouTube: профиль обновлён' : 'YouTube: $name';
  });

  /// Imports the account's liked songs into a local playlist and keeps the list for unlike.
  Future<void> importYoutubeLikedSongs({int limit = 100}) =>
      _perform('Лайки YouTube', () async {
        final (mode, socksPort) = _route();
        final tracks = await _bridge.youtubeLikedSongs(
          limit: limit,
          mode: mode,
          socksPort: socksPort,
        );
        if (tracks.isEmpty) {
          throw StateError('в аккаунте нет лайкнутых треков');
        }
        await _importToLocalPlaylist(
          name: 'Лайки YouTube',
          description: 'Импорт из YouTube Music: ${tracks.length} треков',
          tracks: tracks,
        );
        state = state.copyWith(
          youtubeLikedTracks: tracks,
          youtubeLikedIds: {for (final track in tracks) _youtubeVideoId(track)},
        );
        return 'YouTube: импортировано ${tracks.length} треков';
      });

  /// Loads the account's YouTube Music playlists.
  Future<void> loadYoutubePlaylists({int limit = 50}) =>
      _perform('Плейлисты YouTube', () async {
        final (mode, socksPort) = _route();
        final raw = await _bridge.youtubePlaylistsJson(
          limit: limit,
          mode: mode,
          socksPort: socksPort,
        );
        final playlists = parseRemotePlaylists(raw);
        state = state.copyWith(youtubePlaylists: playlists);
        if (playlists.isEmpty) return 'YouTube: плейлистов не найдено';
        return 'YouTube: плейлистов — ${playlists.length}';
      });

  /// Imports one YouTube Music playlist into the local library.
  Future<void> importYoutubePlaylist({
    required String playlistId,
    required String name,
    int limit = 200,
  }) => _perform('Плейлист YouTube', () async {
    final cleanId = playlistId.trim();
    if (cleanId.isEmpty) throw StateError('выберите плейлист YouTube');
    final (mode, socksPort) = _route();
    final tracks = await _bridge.youtubePlaylistTracks(
      playlistId: cleanId,
      limit: limit,
      mode: mode,
      socksPort: socksPort,
    );
    if (tracks.isEmpty) throw StateError('в плейлисте нет треков');
    final cleanName = name.trim().isEmpty ? 'Плейлист YouTube' : name.trim();
    await _importToLocalPlaylist(
      name: cleanName,
      description: 'Импорт из YouTube Music: ${tracks.length} треков',
      tracks: tracks,
    );
    return 'YouTube: «$cleanName» — импортировано ${tracks.length} треков';
  });

  /// Imports the listening history into a local playlist.
  Future<void> importYoutubeHistory({int limit = 100}) =>
      _perform('История YouTube', () async {
        final (mode, socksPort) = _route();
        final tracks = await _bridge.youtubeHistory(
          limit: limit,
          mode: mode,
          socksPort: socksPort,
        );
        if (tracks.isEmpty) throw StateError('история прослушиваний пуста');
        await _importToLocalPlaylist(
          name: 'История YouTube',
          description: 'История YouTube Music: ${tracks.length} треков',
          tracks: tracks,
        );
        return 'YouTube: импортировано ${tracks.length} треков';
      });

  /// Sets or removes the like on one YouTube video.
  Future<void> setYoutubeLiked({
    required String videoId,
    required bool liked,
  }) => _perform(liked ? 'Лайк YouTube' : 'Снятие лайка YouTube', () async {
    final cleanId = videoId.trim();
    if (cleanId.isEmpty) throw StateError('не указан id видео');
    final (mode, socksPort) = _route();
    await _bridge.youtubeSetLiked(
      videoId: cleanId,
      liked: liked,
      mode: mode,
      socksPort: socksPort,
    );
    final ids = {...state.youtubeLikedIds};
    if (liked) {
      ids.add(cleanId);
    } else {
      ids.remove(cleanId);
    }
    state = state.copyWith(
      youtubeLikedIds: ids,
      youtubeLikedTracks: liked
          ? state.youtubeLikedTracks
          : [
              for (final track in state.youtubeLikedTracks)
                if (_youtubeVideoId(track) != cleanId) track,
            ],
    );
    return liked ? 'YouTube: лайк поставлен' : 'YouTube: лайк убран';
  });

  // ---- Deezer library (ARL session) ------------------------------------------------------

  /// Imports Deezer favorites into a local playlist and keeps the list for like/unlike.
  Future<void> importDeezerFavorites({int limit = 100}) =>
      _perform('Избранное Deezer', () async {
        final (mode, socksPort) = _route();
        final tracks = await _bridge.deezerFetchFavorites(
          limit: limit,
          mode: mode,
          socksPort: socksPort,
        );
        if (tracks.isEmpty) {
          throw StateError('в аккаунте нет избранных треков');
        }
        await _importToLocalPlaylist(
          name: 'Избранное Deezer',
          description: 'Импорт из Deezer: ${tracks.length} треков',
          tracks: tracks,
        );
        state = state.copyWith(
          deezerFavoriteTracks: tracks,
          deezerFavoriteLikedIds: {
            for (final track in tracks) _deezerTrackId(track),
          },
        );
        return 'Deezer: импортировано ${tracks.length} треков';
      });

  /// Loads the signed-in user's Deezer playlists.
  Future<void> loadDeezerPlaylists() => _perform('Плейлисты Deezer', () async {
    final (mode, socksPort) = _route();
    final raw = await _bridge.deezerFetchPlaylistsJson(
      mode: mode,
      socksPort: socksPort,
    );
    final playlists = parseRemotePlaylists(raw);
    state = state.copyWith(deezerPlaylists: playlists);
    if (playlists.isEmpty) return 'Deezer: плейлистов не найдено';
    return 'Deezer: плейлистов — ${playlists.length}';
  });

  /// Imports one Deezer playlist into the local library.
  Future<void> importDeezerPlaylist({
    required String playlistId,
    required String name,
    int limit = 200,
  }) => _perform('Плейлист Deezer', () async {
    final cleanId = playlistId.trim();
    if (cleanId.isEmpty) throw StateError('выберите плейлист Deezer');
    final (mode, socksPort) = _route();
    final tracks = await _bridge.deezerFetchPlaylistTracks(
      playlistId: cleanId,
      limit: limit,
      mode: mode,
      socksPort: socksPort,
    );
    if (tracks.isEmpty) throw StateError('в плейлисте нет треков');
    final cleanName = name.trim().isEmpty ? 'Плейлист Deezer' : name.trim();
    await _importToLocalPlaylist(
      name: cleanName,
      description: 'Импорт из Deezer: ${tracks.length} треков',
      tracks: tracks,
    );
    return 'Deezer: «$cleanName» — импортировано ${tracks.length} треков';
  });

  /// Creates a Deezer playlist from the given track ids.
  Future<void> createDeezerPlaylist({
    required String title,
    required List<String> trackIds,
  }) => _perform('Создание плейлиста Deezer', () async {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) throw StateError('укажите название плейлиста');
    final ids = _cleanIds(trackIds);
    final (mode, socksPort) = _route();
    final created = await _bridge.deezerCreatePlaylist(
      title: cleanTitle,
      trackIds: ids,
      mode: mode,
      socksPort: socksPort,
    );
    final id = created.trim();
    return id.isEmpty
        ? 'Deezer: плейлист «$cleanTitle» создан'
        : 'Deezer: плейлист «$cleanTitle» создан (id $id)';
  });

  /// Adds tracks to an existing Deezer playlist.
  Future<void> addToDeezerPlaylist({
    required String playlistId,
    required List<String> trackIds,
  }) => _perform('Добавление в плейлист Deezer', () async {
    final cleanId = playlistId.trim();
    if (cleanId.isEmpty) throw StateError('укажите id плейлиста Deezer');
    final ids = _cleanIds(trackIds);
    if (ids.isEmpty) throw StateError('укажите id треков Deezer');
    final (mode, socksPort) = _route();
    await _bridge.deezerAddToPlaylist(
      playlistId: cleanId,
      trackIds: ids,
      mode: mode,
      socksPort: socksPort,
    );
    return 'Deezer: добавлено треков — ${ids.length}';
  });

  /// Removes tracks from an existing Deezer playlist.
  Future<void> removeFromDeezerPlaylist({
    required String playlistId,
    required List<String> trackIds,
  }) => _perform('Удаление из плейлиста Deezer', () async {
    final cleanId = playlistId.trim();
    if (cleanId.isEmpty) throw StateError('укажите id плейлиста Deezer');
    final ids = _cleanIds(trackIds);
    if (ids.isEmpty) throw StateError('укажите id треков Deezer');
    final (mode, socksPort) = _route();
    await _bridge.deezerRemoveFromPlaylist(
      playlistId: cleanId,
      trackIds: ids,
      mode: mode,
      socksPort: socksPort,
    );
    return 'Deezer: удалено треков — ${ids.length}';
  });

  /// Sets or removes the favorite flag on one Deezer track.
  Future<void> setDeezerFavorite({
    required String trackId,
    required bool liked,
  }) => _perform(liked ? 'Лайк Deezer' : 'Снятие лайка Deezer', () async {
    final cleanId = trackId.trim();
    if (cleanId.isEmpty) throw StateError('не указан id трека Deezer');
    final (mode, socksPort) = _route();
    await _bridge.deezerSetFavorite(
      trackId: cleanId,
      liked: liked,
      mode: mode,
      socksPort: socksPort,
    );
    final likedIds = {...state.deezerFavoriteLikedIds};
    if (liked) {
      likedIds.add(cleanId);
    } else {
      likedIds.remove(cleanId);
    }
    state = state.copyWith(deezerFavoriteLikedIds: likedIds);
    return liked
        ? 'Deezer: трек добавлен в избранное'
        : 'Deezer: трек убран из избранного';
  });

  // ---- internals -------------------------------------------------------------------------

  Future<void> _perform(String action, Future<String?> Function() body) async {
    if (state.busy) return;
    state = state.copyWith(busy: true, clearError: true, clearInfo: true);
    try {
      final info = await body();
      state = state.copyWith(
        busy: false,
        info: state.error == null ? info : null,
      );
    } catch (error) {
      debugPrint(
        'OmniMusic: accounts action failed: $action '
        '(${error.runtimeType})',
      );
      state = state.copyWith(busy: false, error: _performError(action, error));
    }
  }

  /// Reads the runtime status. Never throws: a broken bridge is reported as an error.
  void _refreshStatus() {
    String raw;
    try {
      raw = _bridge.accountsStatusJson();
    } catch (error) {
      debugPrint(
        'OmniMusic: accounts status refresh skipped (${error.runtimeType})',
      );
      state = state.copyWith(error: 'Статус аккаунтов: ${_decodeError(error)}');
      return;
    }
    _applyStatus(raw);
  }

  void _applyStatus(String raw) {
    state = state.copyWith(status: AccountsStatus.parse(raw));
  }

  Future<String> _readSecret(String key) async {
    try {
      return (await _secrets.read(key)) ?? '';
    } catch (error) {
      debugPrint(
        'OmniMusic: account secret read skipped (${error.runtimeType})',
      );
      return '';
    }
  }

  static bool _isUnsafeToken(String value) =>
      value.length > 4096 || _whitespaceOrControl.hasMatch(value);

  /// Drops a poisoned stored token with a visible warning instead of failing the whole load.
  static String _sanitizeToken(
    String raw,
    String label,
    List<String> warnings,
  ) {
    final value = raw.trim();
    if (value.isEmpty) return '';
    if (_isUnsafeToken(value)) {
      warnings.add(
        '$label: сохранённое значение повреждено — требуется повторный вход',
      );
      return '';
    }
    return value;
  }

  /// Drops a poisoned stored cookie header (newlines, missing pairs, too long).
  static String _sanitizeCookie(
    String raw,
    String label,
    List<String> warnings,
  ) {
    final value = raw.trim();
    if (value.isEmpty) return '';
    if (value.contains('\n') ||
        value.contains('\r') ||
        value.length > 8192 ||
        !value.contains('=')) {
      warnings.add(
        '$label: сохранённый cookie повреждён — требуется повторный вход',
      );
      return '';
    }
    return value;
  }

  /// Stores [tracks] in the local playlist [name], reusing already known tracks and playlists.
  ///
  /// The bridge mints a fresh UUID for every imported item, so repeated imports of the same
  /// remote library would otherwise duplicate tracks and playlists. Tracks are matched by their
  /// remote source hints (`track_sources`), and the local playlist is reused by name when it is
  /// not a smart playlist. Track/playlist pairs are never duplicated.
  Future<String?> _importToLocalPlaylist({
    required String name,
    required String description,
    required List<rust.CanonicalTrack> tracks,
  }) async {
    final db = ref.read(appDatabaseProvider);
    final resolved = await _resolveImportedTracks(db, tracks);
    final playlistId = await _ensureLocalPlaylist(
      db,
      name: name,
      description: description,
    );
    for (final track in resolved) {
      await db.addTrackToPlaylist(playlistId, track.id);
    }
    return playlistId;
  }

  /// Clears the WebView login cookies after a sign-out. A missing platform plugin or any
  /// other failure is non-fatal: the credentials are already removed.
  Future<void> _clearWebLoginCookies() async {
    try {
      await clearWebLoginCookies();
    } catch (error) {
      debugPrint(
        'OmniMusic: web login cookies clear skipped (${error.runtimeType})',
      );
    }
  }

  /// Resolves imported tracks to existing library rows (by remote source hints), so a
  /// re-import returns the same canonical IDs. Tracks without hints are stored as-is.
  Future<List<rust.CanonicalTrack>> _resolveImportedTracks(
    AppDatabase db,
    List<rust.CanonicalTrack> tracks,
  ) async {
    final resolved = <rust.CanonicalTrack>[];
    final usedIds = <String>{};
    final hintToId = <String, String>{};
    for (final track in tracks) {
      final hints = _remoteHints(track);
      if (hints.any((hint) => hintToId.containsKey(hint.key))) continue;
      final existingId = hints.isEmpty
          ? null
          : await _existingTrackIdFor(db, hints);
      final candidate = existingId == null || existingId == track.id
          ? track
          : await _reuseTrackRow(db, track, existingId);
      if (candidate.id.isEmpty || !usedIds.add(candidate.id)) continue;
      for (final hint in _remoteHints(candidate)) {
        hintToId[hint.key] = candidate.id;
      }
      resolved.add(candidate);
    }
    if (resolved.isNotEmpty) {
      await db.upsertTracks(resolved);
    }
    return resolved;
  }

  /// Non-empty remote hints of [track] as `key = "<source>:<remoteId>"` pairs.
  static List<({String key, String sourceId, String remoteId})> _remoteHints(
    rust.CanonicalTrack track,
  ) {
    final out = <({String key, String sourceId, String remoteId})>[];
    for (final entry in track.sourceHints.entries) {
      final source = entry.key.trim();
      final remote = entry.value.trim();
      if (source.isEmpty || remote.isEmpty) continue;
      out.add((key: '$source:$remote', sourceId: source, remoteId: remote));
    }
    return out;
  }

  /// Finds a library row that already owns one of the imported track's remote IDs.
  Future<String?> _existingTrackIdFor(
    AppDatabase db,
    List<({String key, String sourceId, String remoteId})> hints,
  ) async {
    for (final hint in hints) {
      final rows = await db
          .customSelect(
            'SELECT ts.track_id FROM track_sources ts '
            'JOIN tracks t ON t.id = ts.track_id '
            'WHERE ts.source_id = ? AND ts.remote_id = ? LIMIT 1',
            variables: [
              Variable<String>(hint.sourceId),
              Variable<String>(hint.remoteId),
            ],
          )
          .get();
      if (rows.isNotEmpty) return rows.first.read<String>('track_id');
    }
    return null;
  }

  /// Rebuilds [track] under the existing row id, preserving local/cached fields and extra hints.
  Future<rust.CanonicalTrack> _reuseTrackRow(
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
  Future<String> _ensureLocalPlaylist(
    AppDatabase db, {
    required String name,
    String? description,
  }) async {
    for (final playlist in await db.playlists()) {
      if (!playlist.isSmart && playlist.name == name) return playlist.id;
    }
    return db.createPlaylist(name: name, description: description);
  }

  /// Spotify track ids of local favorites and imported Spotify playlists (max 5 seeds).
  Future<List<String>> _spotifySeedIds({int limit = 5}) async {
    final db = ref.read(appDatabaseProvider);
    final candidates = <rust.CanonicalTrack>[];
    candidates.addAll(await db.favoriteTracks());
    candidates.addAll(state.spotifySavedTracks);
    for (final playlist in await db.playlists()) {
      if (playlist.isSmart) continue;
      if (!playlist.name.toLowerCase().contains('spotify')) continue;
      final ids = await db.playlistTrackIds(playlist.id);
      if (ids.isEmpty) continue;
      candidates.addAll(await db.tracksByIds(ids.take(200).toList()));
    }
    final seeds = <String>[];
    for (final track in candidates) {
      final spotifyId = (track.sourceHints['spotify'] ?? '').trim();
      if (spotifyId.isEmpty || seeds.contains(spotifyId)) continue;
      seeds.add(spotifyId);
      if (seeds.length >= limit) break;
    }
    return seeds;
  }

  static String _spotifyTrackId(rust.CanonicalTrack track) {
    final hint = (track.sourceHints['spotify'] ?? '').trim();
    return hint.isEmpty ? track.id : hint;
  }

  static String _youtubeVideoId(rust.CanonicalTrack track) {
    final hint = (track.sourceHints['youtube'] ?? '').trim();
    return hint.isEmpty ? track.id : hint;
  }

  static String _deezerTrackId(rust.CanonicalTrack track) {
    final hint = (track.sourceHints['deezer'] ?? '').trim();
    return hint.isEmpty ? track.id : hint;
  }

  static List<String> _cleanIds(Iterable<String> raw) {
    final out = <String>[];
    for (final item in raw) {
      final value = item.trim();
      if (value.isEmpty || out.contains(value)) continue;
      out.add(value);
    }
    return out;
  }

  static Object? _decodeJson(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    Object? decoded;
    var decodedOk = true;
    try {
      decoded = jsonDecode(trimmed);
    } catch (error) {
      debugPrint(
        'OmniMusic: account payload JSON skipped (${error.runtimeType})',
      );
      decodedOk = false;
    }
    return decodedOk ? decoded : null;
  }

  /// Prefixes a provider message unless the core already labelled it.
  static String _withPrefix(String prefix, Object error) {
    final message = _decodeError(error);
    return message.startsWith('$prefix:') ? message : '$prefix: $message';
  }

  /// Rust errors already carry their provider prefix; local validation errors get [action].
  static String _performError(String action, Object error) {
    final message = _decodeError(error);
    for (final prefix in const ['Spotify:', 'YouTube:', 'Deezer:', 'Qobuz:']) {
      if (message.startsWith(prefix)) return message;
    }
    return '$action: $message';
  }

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
}

Map<String, dynamic>? _mapOf(Object? raw) {
  if (raw is! Map) return null;
  return {for (final entry in raw.entries) entry.key.toString(): entry.value};
}

String? _textOf(Object? raw) {
  if (raw == null) return null;
  final value = raw.toString().trim();
  return value.isEmpty ? null : value;
}

int? _intOf(Object? raw) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  if (raw is String) return int.tryParse(raw.trim());
  return null;
}

final accountsControllerProvider =
    NotifierProvider<AccountsController, AccountsState>(AccountsController.new);
