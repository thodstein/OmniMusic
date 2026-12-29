import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_settings.dart';
import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../core/secret_store.dart';
import '../../src/rust/api.dart' as rust;
import '../vpn/vpn_controller.dart';

/// Keys used in `flutter_secure_storage` (never SQLite / logs / settings JSON).
class TrackerSecretKeys {
  static const lastfmApiKey = 'trackers.lastfm.api_key';
  static const lastfmApiSecret = 'trackers.lastfm.api_secret';
  static const lastfmSessionKey = 'trackers.lastfm.session_key';
  static const lastfmUsername = 'trackers.lastfm.username';
  static const listenbrainzToken = 'trackers.listenbrainz.token';
  static const listenbrainzUser = 'trackers.listenbrainz.username';
}

const String kScrobbleLastfmAction = 'scrobble.lastfm';
const String kScrobbleListenbrainzAction = 'scrobble.listenbrainz';

/// Last.fm / ListenBrainz scrobbling rule: tracks must be longer than 30 s and either played for
/// at least half their duration or completed. Unknown-length tracks scrobble after 4 minutes.
bool isScrobbleEligible({
  required int playedMs,
  required int durationMs,
  bool completed = false,
}) {
  if (durationMs > 0) {
    if (durationMs <= 30000) return false;
    if (completed) return true;
    return playedMs * 2 >= durationMs;
  }
  return completed || playedMs >= 240000;
}

/// Only music playback is scrobbled (radio streams and podcasts are excluded).
bool isScrobbleableKind(String kind) =>
    kind == 'local' ||
    kind == 'youtube' ||
    kind == 'catalog' ||
    kind == 'subsonic';

class TrackerState {
  const TrackerState({
    this.lastfmConfigured = false,
    this.lastfmUsername = '',
    this.listenbrainzConfigured = false,
    this.listenbrainzUsername = '',
    this.pendingCount = 0,
    this.lastfmEnabled = false,
    this.listenbrainzEnabled = false,
    this.scrobbleEnabled = true,
    this.busy = false,
    this.info,
    this.error,
  });

  final bool lastfmConfigured;
  final String lastfmUsername;
  final bool listenbrainzConfigured;
  final String listenbrainzUsername;
  final int pendingCount;
  final bool lastfmEnabled;
  final bool listenbrainzEnabled;
  final bool scrobbleEnabled;
  final bool busy;
  final String? info;
  final String? error;

  TrackerState copyWith({
    bool? lastfmConfigured,
    String? lastfmUsername,
    bool? listenbrainzConfigured,
    String? listenbrainzUsername,
    int? pendingCount,
    bool? lastfmEnabled,
    bool? listenbrainzEnabled,
    bool? scrobbleEnabled,
    bool? busy,
    String? info,
    String? error,
    bool clearMessages = false,
  }) => TrackerState(
    lastfmConfigured: lastfmConfigured ?? this.lastfmConfigured,
    lastfmUsername: lastfmUsername ?? this.lastfmUsername,
    listenbrainzConfigured:
        listenbrainzConfigured ?? this.listenbrainzConfigured,
    listenbrainzUsername: listenbrainzUsername ?? this.listenbrainzUsername,
    pendingCount: pendingCount ?? this.pendingCount,
    lastfmEnabled: lastfmEnabled ?? this.lastfmEnabled,
    listenbrainzEnabled: listenbrainzEnabled ?? this.listenbrainzEnabled,
    scrobbleEnabled: scrobbleEnabled ?? this.scrobbleEnabled,
    busy: busy ?? this.busy,
    info: clearMessages ? null : (info ?? this.info),
    error: clearMessages ? null : (error ?? this.error),
  );
}

class TrackerController extends Notifier<TrackerState> {
  late CoreBridge _bridge;

  @override
  TrackerState build() {
    _bridge = ref.watch(coreBridgeProvider);
    final settings = ref.watch(appSettingsProvider);
    return TrackerState(
      lastfmEnabled: settings.lastfmEnabled,
      listenbrainzEnabled: settings.listenbrainzEnabled,
      scrobbleEnabled: settings.scrobbleEnabled,
    );
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
    return (
      proxyPort == null ? rust.VpnMode.directOnly : rust.VpnMode.auto,
      proxyPort,
    );
  }

  Future<void> refreshStatus() async {
    final store = ref.read(secretStoreProvider);
    final db = ref.read(appDatabaseProvider);
    final settings = ref.read(appSettingsProvider);
    final lastfmKey = await store.read(TrackerSecretKeys.lastfmApiKey);
    final lastfmSecret = await store.read(TrackerSecretKeys.lastfmApiSecret);
    final lastfmSession = await store.read(TrackerSecretKeys.lastfmSessionKey);
    final lastfmUser = await store.read(TrackerSecretKeys.lastfmUsername);
    final lbToken = await store.read(TrackerSecretKeys.listenbrainzToken);
    final lbUser = await store.read(TrackerSecretKeys.listenbrainzUser);
    final pending = await db.offlineQueueCount();
    state = state.copyWith(
      lastfmConfigured:
          (lastfmKey ?? '').isNotEmpty &&
          (lastfmSecret ?? '').isNotEmpty &&
          (lastfmSession ?? '').isNotEmpty,
      lastfmUsername: lastfmUser ?? '',
      listenbrainzConfigured: (lbToken ?? '').isNotEmpty,
      listenbrainzUsername: lbUser ?? '',
      pendingCount: pending,
      lastfmEnabled: settings.lastfmEnabled,
      listenbrainzEnabled: settings.listenbrainzEnabled,
      scrobbleEnabled: settings.scrobbleEnabled,
    );
  }

  Future<void> configureLastfm({
    required String apiKey,
    required String apiSecret,
    required String username,
    required String password,
  }) async {
    final cleanKey = apiKey.trim();
    final cleanSecret = apiSecret.trim();
    final cleanUser = username.trim();
    if (cleanKey.isEmpty ||
        cleanSecret.isEmpty ||
        cleanUser.isEmpty ||
        password.isEmpty) {
      state = state.copyWith(
        error: 'Last.fm: заполните API key, secret, логин и пароль',
        clearMessages: true,
      );
      return;
    }
    state = state.copyWith(busy: true, clearMessages: true);
    try {
      final (mode, proxyPort) = _route();
      final sessionKey = await _bridge.lastfmAuth(
        apiKey: cleanKey,
        apiSecret: cleanSecret,
        username: cleanUser,
        password: password,
        mode: mode,
        socksPort: proxyPort,
      );
      final store = ref.read(secretStoreProvider);
      await store.write(TrackerSecretKeys.lastfmApiKey, cleanKey);
      await store.write(TrackerSecretKeys.lastfmApiSecret, cleanSecret);
      await store.write(TrackerSecretKeys.lastfmSessionKey, sessionKey);
      await store.write(TrackerSecretKeys.lastfmUsername, cleanUser);
      await ref.read(appSettingsProvider.notifier).setLastfmEnabled(true);
      if (!ref.read(appSettingsProvider).scrobbleEnabled) {
        await ref.read(appSettingsProvider.notifier).setScrobbleEnabled(true);
      }
      state = state.copyWith(
        busy: false,
        lastfmConfigured: true,
        lastfmUsername: cleanUser,
        lastfmEnabled: true,
        info: 'Last.fm подключён: $cleanUser',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Last.fm: $error');
    }
  }

  Future<void> configureLastfmSession({
    required String apiKey,
    required String apiSecret,
    required String sessionKey,
    required String username,
  }) async {
    final cleanKey = apiKey.trim();
    final cleanSecret = apiSecret.trim();
    final cleanSession = sessionKey.trim();
    final cleanUser = username.trim().isEmpty ? 'Last.fm' : username.trim();
    if (cleanKey.isEmpty || cleanSecret.isEmpty || cleanSession.isEmpty) {
      state = state.copyWith(
        error: 'Last.fm: заполните API key, secret и session key',
        clearMessages: true,
      );
      return;
    }
    final store = ref.read(secretStoreProvider);
    await store.write(TrackerSecretKeys.lastfmApiKey, cleanKey);
    await store.write(TrackerSecretKeys.lastfmApiSecret, cleanSecret);
    await store.write(TrackerSecretKeys.lastfmSessionKey, cleanSession);
    await store.write(TrackerSecretKeys.lastfmUsername, cleanUser);
    await ref.read(appSettingsProvider.notifier).setLastfmEnabled(true);
    state = state.copyWith(
      lastfmConfigured: true,
      lastfmUsername: cleanUser,
      lastfmEnabled: true,
      info: 'Last.fm session key сохранён',
    );
  }

  Future<void> disconnectLastfm() async {
    final store = ref.read(secretStoreProvider);
    await store.delete(TrackerSecretKeys.lastfmApiKey);
    await store.delete(TrackerSecretKeys.lastfmApiSecret);
    await store.delete(TrackerSecretKeys.lastfmSessionKey);
    await store.delete(TrackerSecretKeys.lastfmUsername);
    await ref.read(appSettingsProvider.notifier).setLastfmEnabled(false);
    state = state.copyWith(
      lastfmConfigured: false,
      lastfmUsername: '',
      lastfmEnabled: false,
      info: 'Last.fm отключён',
    );
  }

  Future<void> configureListenbrainz(String token) async {
    final cleanToken = token.trim();
    if (cleanToken.isEmpty) {
      state = state.copyWith(
        error: 'ListenBrainz: введите токен',
        clearMessages: true,
      );
      return;
    }
    state = state.copyWith(busy: true, clearMessages: true);
    try {
      final (mode, proxyPort) = _route();
      final username = await _bridge.listenbrainzValidateToken(
        token: cleanToken,
        mode: mode,
        socksPort: proxyPort,
      );
      final store = ref.read(secretStoreProvider);
      await store.write(TrackerSecretKeys.listenbrainzToken, cleanToken);
      await store.write(TrackerSecretKeys.listenbrainzUser, username);
      await ref.read(appSettingsProvider.notifier).setListenbrainzEnabled(true);
      if (!ref.read(appSettingsProvider).scrobbleEnabled) {
        await ref.read(appSettingsProvider.notifier).setScrobbleEnabled(true);
      }
      state = state.copyWith(
        busy: false,
        listenbrainzConfigured: true,
        listenbrainzUsername: username,
        listenbrainzEnabled: true,
        info: 'ListenBrainz подключён: $username',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'ListenBrainz: $error');
    }
  }

  Future<void> disconnectListenbrainz() async {
    final store = ref.read(secretStoreProvider);
    await store.delete(TrackerSecretKeys.listenbrainzToken);
    await store.delete(TrackerSecretKeys.listenbrainzUser);
    await ref.read(appSettingsProvider.notifier).setListenbrainzEnabled(false);
    state = state.copyWith(
      listenbrainzConfigured: false,
      listenbrainzUsername: '',
      listenbrainzEnabled: false,
      info: 'ListenBrainz отключён',
    );
  }

  Future<void> setScrobbleEnabled(bool enabled) async {
    await ref.read(appSettingsProvider.notifier).setScrobbleEnabled(enabled);
    state = state.copyWith(scrobbleEnabled: enabled);
  }

  Future<void> setLastfmEnabled(bool enabled) async {
    await ref.read(appSettingsProvider.notifier).setLastfmEnabled(enabled);
    state = state.copyWith(lastfmEnabled: enabled);
  }

  Future<void> setListenbrainzEnabled(bool enabled) async {
    await ref
        .read(appSettingsProvider.notifier)
        .setListenbrainzEnabled(enabled);
    state = state.copyWith(listenbrainzEnabled: enabled);
  }

  Future<void> _enqueue(String action, Map<String, dynamic> payload) async {
    try {
      final db = ref.read(appDatabaseProvider);
      await db.enqueueUniqueOfflineAction(action, jsonEncode(payload));
    } catch (_) {
      // Queueing is best-effort; the next scrobble will retry independently.
    }
  }

  /// Sends `now playing` to configured providers (best-effort, never queued).
  Future<void> onTrackStarted({
    required String kind,
    required String title,
    required List<String> artists,
    String? album,
    required int durationMs,
  }) async {
    final settings = ref.read(appSettingsProvider);
    if (!settings.scrobbleEnabled || !isScrobbleableKind(kind)) return;
    if (title.trim().isEmpty || artists.isEmpty) return;
    if (durationMs > 0 && durationMs <= 30000) return;
    final artist = artists.join(', ');
    final store = ref.read(secretStoreProvider);
    final (mode, proxyPort) = _route();
    if (settings.lastfmEnabled) {
      final apiKey = await store.read(TrackerSecretKeys.lastfmApiKey);
      final secret = await store.read(TrackerSecretKeys.lastfmApiSecret);
      final session = await store.read(TrackerSecretKeys.lastfmSessionKey);
      if (apiKey != null && secret != null && session != null) {
        try {
          await _bridge.lastfmNowPlaying(
            apiKey: apiKey,
            apiSecret: secret,
            sessionKey: session,
            artist: artist,
            title: title,
            album: album,
            durationMs: BigInt.from(durationMs),
            mode: mode,
            socksPort: proxyPort,
          );
        } catch (_) {
          // now-playing is ephemeral; ignore network errors.
        }
      }
    }
    if (settings.listenbrainzEnabled) {
      final token = await store.read(TrackerSecretKeys.listenbrainzToken);
      if (token != null) {
        try {
          await _bridge.listenbrainzPlayingNow(
            token: token,
            artist: artist,
            title: title,
            album: album,
            durationMs: BigInt.from(durationMs),
            mode: mode,
            socksPort: proxyPort,
          );
        } catch (_) {
          // now-playing is ephemeral; ignore network errors.
        }
      }
    }
  }

  /// Reports a completed/skipped session to Last.fm / ListenBrainz, queueing failures offline.
  Future<void> onTrackFinished({
    required String kind,
    required String title,
    required List<String> artists,
    String? album,
    required int startedAtMs,
    required int playedMs,
    required int durationMs,
    required bool completed,
  }) async {
    final settings = ref.read(appSettingsProvider);
    if (!settings.scrobbleEnabled || !isScrobbleableKind(kind)) return;
    if (title.trim().isEmpty || artists.isEmpty) return;
    if (!isScrobbleEligible(
      playedMs: playedMs,
      durationMs: durationMs,
      completed: completed,
    )) {
      return;
    }
    final artist = artists.join(', ');
    final timestamp = (startedAtMs ~/ 1000).clamp(0, 4000000000);
    final store = ref.read(secretStoreProvider);
    final (mode, proxyPort) = _route();
    var queued = false;

    if (settings.lastfmEnabled) {
      final apiKey = await store.read(TrackerSecretKeys.lastfmApiKey);
      final secret = await store.read(TrackerSecretKeys.lastfmApiSecret);
      final session = await store.read(TrackerSecretKeys.lastfmSessionKey);
      if (apiKey != null && secret != null && session != null) {
        try {
          await _bridge.lastfmScrobble(
            apiKey: apiKey,
            apiSecret: secret,
            sessionKey: session,
            artist: artist,
            title: title,
            album: album,
            timestamp: timestamp,
            durationMs: BigInt.from(durationMs),
            mode: mode,
            socksPort: proxyPort,
          );
        } catch (_) {
          await _enqueue(kScrobbleLastfmAction, {
            'artist': artist,
            'title': title,
            'album': album,
            'timestamp': timestamp,
            'duration_ms': durationMs,
          });
          queued = true;
        }
      }
    }
    if (settings.listenbrainzEnabled) {
      final token = await store.read(TrackerSecretKeys.listenbrainzToken);
      if (token != null) {
        try {
          await _bridge.listenbrainzScrobble(
            token: token,
            artist: artist,
            title: title,
            album: album,
            timestamp: timestamp,
            durationMs: BigInt.from(durationMs),
            mode: mode,
            socksPort: proxyPort,
          );
        } catch (_) {
          await _enqueue(kScrobbleListenbrainzAction, {
            'artist': artist,
            'title': title,
            'album': album,
            'timestamp': timestamp,
            'duration_ms': durationMs,
          });
          queued = true;
        }
      }
    }
    if (queued) {
      final pending = await ref.read(appDatabaseProvider).offlineQueueCount();
      state = state.copyWith(
        pendingCount: pending,
        info: 'Скроббл отложен в офлайн-очередь ($pending)',
      );
    }
  }

  /// Flushes pending offline scrobble actions with exponential backoff on failure.
  Future<void> flushQueue() async {
    final db = ref.read(appDatabaseProvider);
    final rows = await db.pendingOfflineActions(limit: 50);
    if (rows.isEmpty) {
      state = state.copyWith(
        pendingCount: 0,
        info: 'Очередь скробблинга пуста',
      );
      return;
    }
    state = state.copyWith(busy: true, clearMessages: true);
    final store = ref.read(secretStoreProvider);
    final (mode, proxyPort) = _route();
    var sent = 0;
    var failed = 0;
    for (final row in rows) {
      final id = row['id'] as int;
      final action = row['action_type'] as String;
      final payloadRaw = row['payload_json'] as String;
      final attempts = (row['attempts'] as int?) ?? 0;
      Map<String, dynamic> payload;
      try {
        payload = (jsonDecode(payloadRaw) as Map).cast<String, dynamic>();
      } catch (_) {
        await db.markOfflineAction(id, status: 'failed', error: 'bad payload');
        failed++;
        continue;
      }
      final artist = payload['artist'] as String? ?? '';
      final title = payload['title'] as String? ?? '';
      final album = payload['album'] as String?;
      final timestamp = (payload['timestamp'] as num?)?.toInt() ?? 0;
      final durationMs = (payload['duration_ms'] as num?)?.toInt() ?? 0;
      try {
        if (action == kScrobbleLastfmAction) {
          final apiKey = await store.read(TrackerSecretKeys.lastfmApiKey);
          final secret = await store.read(TrackerSecretKeys.lastfmApiSecret);
          final session = await store.read(TrackerSecretKeys.lastfmSessionKey);
          if (apiKey == null || secret == null || session == null) {
            throw StateError('Last.fm не настроен');
          }
          await _bridge.lastfmScrobble(
            apiKey: apiKey,
            apiSecret: secret,
            sessionKey: session,
            artist: artist,
            title: title,
            album: album,
            timestamp: timestamp,
            durationMs: BigInt.from(durationMs),
            mode: mode,
            socksPort: proxyPort,
          );
        } else if (action == kScrobbleListenbrainzAction) {
          final token = await store.read(TrackerSecretKeys.listenbrainzToken);
          if (token == null) throw StateError('ListenBrainz не настроен');
          await _bridge.listenbrainzScrobble(
            token: token,
            artist: artist,
            title: title,
            album: album,
            timestamp: timestamp,
            durationMs: BigInt.from(durationMs),
            mode: mode,
            socksPort: proxyPort,
          );
        } else {
          // Not a scrobble action: leave it for a future worker.
          continue;
        }
        await db.markOfflineAction(id, status: 'done');
        sent++;
      } catch (error) {
        final delaySec = (60 * (1 << attempts.clamp(0, 5))).clamp(30, 1800);
        await db.markOfflineAction(
          id,
          status: 'pending',
          error: '$error'.substring(0, '$error'.length.clamp(0, 300)),
          retryDelayMs: delaySec * 1000,
        );
        failed++;
      }
    }
    final pending = await db.offlineQueueCount();
    state = state.copyWith(
      busy: false,
      pendingCount: pending,
      info: sent > 0
          ? 'Отправлено: $sent${failed > 0 ? ', ошибок: $failed' : ''}'
          : 'Не удалось отправить: $failed',
      error: sent == 0 && failed > 0 ? 'Офлайн-очередь: $failed ошибок' : null,
    );
  }

  /// Last.fm `track.getSimilar` recommendations (requires configured API credentials).
  Future<List<rust.CanonicalTrack>> similarTracks(
    String artist,
    String title, {
    int limit = 20,
  }) async {
    final store = ref.read(secretStoreProvider);
    final apiKey = await store.read(TrackerSecretKeys.lastfmApiKey);
    final secret = await store.read(TrackerSecretKeys.lastfmApiSecret);
    if (apiKey == null || secret == null) {
      throw StateError('Last.fm: укажите API key и secret в настройках');
    }
    final (mode, proxyPort) = _route();
    return _bridge.lastfmSimilarTracks(
      apiKey: apiKey,
      apiSecret: secret,
      artist: artist,
      title: title,
      limit: limit,
      mode: mode,
      socksPort: proxyPort,
    );
  }

  Future<void> love(String artist, String title) async {
    final store = ref.read(secretStoreProvider);
    final apiKey = await store.read(TrackerSecretKeys.lastfmApiKey);
    final secret = await store.read(TrackerSecretKeys.lastfmApiSecret);
    final session = await store.read(TrackerSecretKeys.lastfmSessionKey);
    if (apiKey == null || secret == null || session == null) {
      state = state.copyWith(error: 'Last.fm не настроен');
      return;
    }
    final (mode, proxyPort) = _route();
    try {
      await _bridge.lastfmLove(
        apiKey: apiKey,
        apiSecret: secret,
        sessionKey: session,
        artist: artist,
        title: title,
        mode: mode,
        socksPort: proxyPort,
      );
      state = state.copyWith(info: 'Last.fm: отмечено «Люблю»');
    } catch (error) {
      state = state.copyWith(error: 'Last.fm: $error');
    }
  }
}

final trackerControllerProvider =
    NotifierProvider<TrackerController, TrackerState>(TrackerController.new);
