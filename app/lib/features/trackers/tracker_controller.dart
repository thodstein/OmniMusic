import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_settings.dart';
import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../core/public_keys.dart';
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
  static const acoustidUserKey = 'acoustid.user_key';

  /// Legacy Settings field key, kept in sync with [acoustidUserKey] for older lookups.
  static const acoustidLegacyKey = 'acoustid.key';
}

const String kScrobbleLastfmAction = 'scrobble.lastfm';
const String kScrobbleListenbrainzAction = 'scrobble.listenbrainz';

int? _trackerErrorCode(String text) {
  final apiMatch = RegExp(r'api error\s+(\d+)').firstMatch(text);
  if (apiMatch != null) return int.tryParse(apiMatch.group(1)!);
  final codeMatch = RegExp(r'\(code\s+(\d+)\)').firstMatch(text);
  if (codeMatch != null) return int.tryParse(codeMatch.group(1)!);
  final errorMatch = RegExp(r'error\s+(\d+)').firstMatch(text);
  return errorMatch == null ? null : int.tryParse(errorMatch.group(1)!);
}

/// True when Last.fm refused `auth.getSession` only because the user has not confirmed the
/// authorization page yet (API error 14: token has not been authorized).
bool isLastFmAuthPending(Object error) {
  final text = '$error';
  return _trackerErrorCode(text) == 14 ||
      text.toLowerCase().contains('not been authorized');
}

/// Converts raw Rust/bridge error strings into clear Russian user-facing messages.
String describeTrackerError(Object error) {
  final text = '$error';
  final lower = text.toLowerCase();
  final code = _trackerErrorCode(text);
  if (isLastFmAuthPending(error)) {
    return 'Доступ ещё не подтверждён на сайте Last.fm — завершите вход в браузере и повторите';
  }
  if (code == 4 || lower.contains('authentication failed')) {
    return 'Last.fm отклонил авторизацию: проверьте API key/secret и логин/пароль';
  }
  if (code == 9 || lower.contains('session key is invalid')) {
    return 'Сессия Last.fm недействительна или истекла — войдите заново';
  }
  if (code == 15 || lower.contains('token has expired')) {
    return 'Токен Last.fm истёк — начните вход заново';
  }
  if (code == 21 || lower.contains('user_key_required')) {
    return 'AcoustID требует персональный ключ (ошибка 21, user_key_required) — укажите ключ с acoustid.org/api-keys';
  }
  if (code == 401 || lower.contains('token is invalid')) {
    return 'Токен ListenBrainz недействителен или отозван — создайте новый в настройках ListenBrainz';
  }
  if (code == 429) {
    return 'Слишком частые запросы ListenBrainz (лимит 1 запрос/с) — повторите через секунду';
  }
  if (code == 29 || code == 33) {
    return 'Превышен лимит запросов Last.fm — повторите попытку позже';
  }
  if (lower.contains('rate limit')) {
    return 'Слишком частые запросы (лимит сервиса) — повторите попытку через секунду';
  }
  return text;
}

/// A started Last.fm web authorization flow (token + browser URL).
class LastFmWebAuthStart {
  const LastFmWebAuthStart({
    required this.apiKey,
    required this.apiSecret,
    required this.token,
    required this.authUrl,
  });

  final String apiKey;
  final String apiSecret;
  final String token;
  final String authUrl;
}

enum LastFmWebAuthStatus { authorized, pending, failed }

/// Result of polling `auth.getSession` for a web token.
class LastFmWebAuthOutcome {
  const LastFmWebAuthOutcome._({
    required this.status,
    this.username = '',
    this.message,
  });

  const LastFmWebAuthOutcome.authorized(String username)
    : this._(
        status: LastFmWebAuthStatus.authorized,
        username: username,
        message: 'Last.fm подключён: $username',
      );

  const LastFmWebAuthOutcome.pending()
    : this._(
        status: LastFmWebAuthStatus.pending,
        message: 'Ожидаем подтверждение на сайте Last.fm…',
      );

  const LastFmWebAuthOutcome.failed(String message)
    : this._(status: LastFmWebAuthStatus.failed, message: message);

  final LastFmWebAuthStatus status;
  final String username;
  final String? message;
}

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
    final lastfmSession = await store.read(TrackerSecretKeys.lastfmSessionKey);
    final lastfmUser = await store.read(TrackerSecretKeys.lastfmUsername);
    final lbToken = await store.read(TrackerSecretKeys.listenbrainzToken);
    final lbUser = await store.read(TrackerSecretKeys.listenbrainzUser);
    final pending = await db.offlineQueueCount();
    state = state.copyWith(
      // API key/secret fall back to the public built-in app credentials, so a stored
      // session key is enough to consider Last.fm configured.
      lastfmConfigured: (lastfmSession ?? '').isNotEmpty,
      lastfmUsername: lastfmUser ?? '',
      listenbrainzConfigured: (lbToken ?? '').isNotEmpty,
      listenbrainzUsername: lbUser ?? '',
      pendingCount: pending,
      lastfmEnabled: settings.lastfmEnabled,
      listenbrainzEnabled: settings.listenbrainzEnabled,
      scrobbleEnabled: settings.scrobbleEnabled,
    );
  }

  /// Resolves Last.fm API credentials: entered value > saved value > public app default.
  Future<(String, String)> _lastfmCredentials({
    String? apiKey,
    String? apiSecret,
  }) async {
    final store = ref.read(secretStoreProvider);
    final savedKey = (await store.read(TrackerSecretKeys.lastfmApiKey))?.trim();
    final savedSecret = (await store.read(TrackerSecretKeys.lastfmApiSecret))
        ?.trim();
    final enteredKey = apiKey?.trim() ?? '';
    final enteredSecret = apiSecret?.trim() ?? '';
    final key = enteredKey.isNotEmpty
        ? enteredKey
        : (savedKey != null && savedKey.isNotEmpty
              ? savedKey
              : PublicKeys.lastFmApiKey);
    final secret = enteredSecret.isNotEmpty
        ? enteredSecret
        : (savedSecret != null && savedSecret.isNotEmpty
              ? savedSecret
              : PublicKeys.lastFmApiSecret);
    return (key, secret);
  }

  Future<void> configureLastfm({
    required String apiKey,
    required String apiSecret,
    required String username,
    required String password,
  }) async {
    final (cleanKey, cleanSecret) = await _lastfmCredentials(
      apiKey: apiKey,
      apiSecret: apiSecret,
    );
    final cleanUser = username.trim();
    if (cleanUser.isEmpty || password.isEmpty) {
      state = state.copyWith(
        error: 'Last.fm: укажите логин и пароль',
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
      state = state.copyWith(
        busy: false,
        error: 'Last.fm: ${describeTrackerError(error)}',
      );
    }
  }

  /// Step 1 of Last.fm web onboarding: requests a signed `auth.getToken` and returns the URL
  /// the user must open in the browser.
  Future<LastFmWebAuthStart> startLastFmWebAuth({
    String? apiKey,
    String? apiSecret,
  }) async {
    final (cleanKey, cleanSecret) = await _lastfmCredentials(
      apiKey: apiKey,
      apiSecret: apiSecret,
    );
    state = state.copyWith(busy: true, clearMessages: true);
    try {
      final (mode, proxyPort) = _route();
      final token = await _bridge.lastfmAuthToken(
        apiKey: cleanKey,
        apiSecret: cleanSecret,
        mode: mode,
        socksPort: proxyPort,
      );
      final cleanToken = token.trim();
      if (cleanToken.isEmpty) {
        throw StateError('Last.fm не вернул токен авторизации');
      }
      final url = _bridge.lastfmAuthUrl(apiKey: cleanKey, token: cleanToken);
      state = state.copyWith(
        busy: false,
        info: 'Откройте страницу Last.fm и подтвердите доступ, затем нажмите «Я подтвердил»',
      );
      return LastFmWebAuthStart(
        apiKey: cleanKey,
        apiSecret: cleanSecret,
        token: cleanToken,
        authUrl: url,
      );
    } catch (error) {
      final message = describeTrackerError(error);
      state = state.copyWith(busy: false, error: 'Last.fm: $message');
      throw StateError(message);
    }
  }

  /// Step 2/3 of Last.fm web onboarding: polls `auth.getSession` for the token and stores the
  /// resulting session key in the secure store. Returns `pending` while the user has not
  /// confirmed the authorization page yet (Last.fm API error 14).
  Future<LastFmWebAuthOutcome> completeLastFmWebAuth({
    required String token,
    String? apiKey,
    String? apiSecret,
  }) async {
    final cleanToken = token.trim();
    if (cleanToken.isEmpty) {
      return const LastFmWebAuthOutcome.failed(
        'Last.fm: отсутствует токен авторизации',
      );
    }
    final (cleanKey, cleanSecret) = await _lastfmCredentials(
      apiKey: apiKey,
      apiSecret: apiSecret,
    );
    try {
      final (mode, proxyPort) = _route();
      final session = await _bridge.lastfmAuthSession(
        apiKey: cleanKey,
        apiSecret: cleanSecret,
        token: cleanToken,
        mode: mode,
        socksPort: proxyPort,
      );
      final sessionKey = session.sessionKey.trim();
      if (sessionKey.isEmpty) {
        return const LastFmWebAuthOutcome.failed(
          'Last.fm не вернул session key',
        );
      }
      final username = session.username.trim().isEmpty
          ? 'Last.fm'
          : session.username.trim();
      await configureLastfmSession(
        apiKey: cleanKey,
        apiSecret: cleanSecret,
        sessionKey: sessionKey,
        username: username,
      );
      return LastFmWebAuthOutcome.authorized(username);
    } catch (error) {
      if (isLastFmAuthPending(error)) {
        return const LastFmWebAuthOutcome.pending();
      }
      final message = describeTrackerError(error);
      state = state.copyWith(error: 'Last.fm: $message');
      return LastFmWebAuthOutcome.failed(message);
    }
  }

  Future<void> configureLastfmSession({
    required String apiKey,
    required String apiSecret,
    required String sessionKey,
    required String username,
  }) async {
    final (cleanKey, cleanSecret) = await _lastfmCredentials(
      apiKey: apiKey,
      apiSecret: apiSecret,
    );
    final cleanSession = sessionKey.trim();
    final cleanUser = username.trim().isEmpty ? 'Last.fm' : username.trim();
    if (cleanSession.isEmpty) {
      state = state.copyWith(
        error: 'Last.fm: укажите session key',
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
    if (!ref.read(appSettingsProvider).scrobbleEnabled) {
      await ref.read(appSettingsProvider.notifier).setScrobbleEnabled(true);
    }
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
    await connectListenBrainz(token);
  }

  /// Validates the ListenBrainz token once (`validate-token`), stores it in the secure store
  /// and enables ListenBrainz scrobbling. Returns a typed result for the onboarding wizard.
  Future<({bool ok, String message})> connectListenBrainz(String token) async {
    final cleanToken = token.trim();
    if (cleanToken.isEmpty) {
      const message = 'ListenBrainz: введите токен';
      state = state.copyWith(error: message, clearMessages: true);
      return (ok: false, message: message);
    }
    state = state.copyWith(busy: true, clearMessages: true);
    try {
      final (mode, proxyPort) = _route();
      final result = await _bridge.listenbrainzValidateTokenInfo(
        token: cleanToken,
        mode: mode,
        socksPort: proxyPort,
      );
      final username = result.username.trim();
      if (!result.valid || username.isEmpty) {
        final detail = result.message?.trim();
        final message =
            'ListenBrainz: ${describeTrackerError(detail == null || detail.isEmpty ? 'токен недействителен' : detail)}';
        state = state.copyWith(busy: false, error: message);
        return (ok: false, message: message);
      }
      final store = ref.read(secretStoreProvider);
      await store.write(TrackerSecretKeys.listenbrainzToken, cleanToken);
      await store.write(TrackerSecretKeys.listenbrainzUser, username);
      await ref.read(appSettingsProvider.notifier).setListenbrainzEnabled(true);
      if (!ref.read(appSettingsProvider).scrobbleEnabled) {
        await ref.read(appSettingsProvider.notifier).setScrobbleEnabled(true);
      }
      final message = 'ListenBrainz подключён: $username';
      state = state.copyWith(
        busy: false,
        listenbrainzConfigured: true,
        listenbrainzUsername: username,
        listenbrainzEnabled: true,
        info: message,
      );
      return (ok: true, message: message);
    } catch (error) {
      final message = 'ListenBrainz: ${describeTrackerError(error)}';
      state = state.copyWith(busy: false, error: message);
      return (ok: false, message: message);
    }
  }

  /// Validates a ListenBrainz token without saving it (one `validate-token` request).
  Future<({bool valid, String username, String? message})>
  validateListenBrainzToken(String token) async {
    final cleanToken = token.trim();
    if (cleanToken.isEmpty) {
      return (
        valid: false,
        username: '',
        message: 'Введите токен ListenBrainz',
      );
    }
    try {
      final (mode, proxyPort) = _route();
      final result = await _bridge.listenbrainzValidateTokenInfo(
        token: cleanToken,
        mode: mode,
        socksPort: proxyPort,
      );
      final username = result.username.trim();
      if (!result.valid || username.isEmpty) {
        return (
          valid: false,
          username: username,
          message: result.message ?? 'Токен ListenBrainz недействителен',
        );
      }
      return (
        valid: true,
        username: username,
        message: result.message ?? 'Токен действителен',
      );
    } catch (error) {
      return (valid: false, username: '', message: describeTrackerError(error));
    }
  }

  /// Reads the saved AcoustID personal user key (new key, legacy key or custom app key).
  Future<String> loadAcoustidUserKey() async {
    final store = ref.read(secretStoreProvider);
    final userKey =
        (await store.read(TrackerSecretKeys.acoustidUserKey))?.trim() ?? '';
    if (userKey.isNotEmpty) return userKey;
    final legacy =
        (await store.read(TrackerSecretKeys.acoustidLegacyKey))?.trim() ?? '';
    if (legacy.isNotEmpty && legacy != PublicKeys.acoustidApplicationKey) {
      return legacy;
    }
    final settingsKey = ref.read(appSettingsProvider).acoustidKey.trim();
    if (settingsKey.isNotEmpty &&
        settingsKey != PublicKeys.acoustidApplicationKey) {
      return settingsKey;
    }
    return '';
  }

  /// Stores the AcoustID personal user key and mirrors the legacy Settings field.
  Future<void> saveAcoustidUserKey(String userKey) async {
    final clean = userKey.trim();
    final store = ref.read(secretStoreProvider);
    final settings = ref.read(appSettingsProvider);
    if (clean.isEmpty) {
      await store.delete(TrackerSecretKeys.acoustidUserKey);
      await store.delete(TrackerSecretKeys.acoustidLegacyKey);
      await ref
          .read(appSettingsProvider.notifier)
          .update(settings.copyWith(acoustidKey: ''));
      state = state.copyWith(info: 'Ключ AcoustID очищен');
      return;
    }
    await store.write(TrackerSecretKeys.acoustidUserKey, clean);
    await store.write(TrackerSecretKeys.acoustidLegacyKey, clean);
    await ref
        .read(appSettingsProvider.notifier)
        .update(settings.copyWith(acoustidKey: clean));
    state = state.copyWith(
      info: 'Ключ AcoustID сохранён в защищённом хранилище',
    );
  }

  /// AcoustID lookup that sends the saved personal key as `user=<key>` (error 21 gets a clear
  /// explanation). An empty key keeps the legacy app-key-only lookup for backward compatibility.
  Future<String> acoustidLookup({
    required String fingerprint,
    required int durationS,
    String clientKey = '',
    String? userKey,
  }) async {
    final store = ref.read(secretStoreProvider);
    final storedKey =
        userKey ?? (await store.read(TrackerSecretKeys.acoustidUserKey)) ?? '';
    final cleanClientKey = clientKey.trim().isNotEmpty
        ? clientKey.trim()
        : ((await store.read(TrackerSecretKeys.acoustidLegacyKey))?.trim() ??
              '');
    final (mode, proxyPort) = _route();
    try {
      return await _bridge.acoustidLookupJsonWithUserKey(
        fingerprint: fingerprint,
        durationS: durationS,
        clientKey: cleanClientKey.isEmpty
            ? PublicKeys.acoustidApplicationKey
            : cleanClientKey,
        userKey: storedKey.trim(),
        mode: mode,
        socksPort: proxyPort,
      );
    } catch (error) {
      final message = describeTrackerError(error);
      state = state.copyWith(error: message);
      throw StateError(message);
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

  Future<(String, String)> _cleanMetadata(String artist, String title) async {
    final rules = ref.read(appSettingsProvider).scrobbleRulesJson.trim();
    if (rules.isEmpty) return (artist, title);
    try {
      final raw = await _bridge.scrobbleCleanMetadata(
        artist: artist,
        title: title,
        rulesJson: rules,
      );
      final decoded = (jsonDecode(raw) as Map).cast<String, dynamic>();
      return (
        (decoded['artist'] as String?) ?? artist,
        (decoded['title'] as String?) ?? title,
      );
    } catch (_) {
      // Invalid rules must never block scrobbling; fall back to raw metadata.
      return (artist, title);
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
    final cleaned = await _cleanMetadata(artists.join(', '), title);
    final artist = cleaned.$1;
    final cleanTitle = cleaned.$2;
    final store = ref.read(secretStoreProvider);
    final (mode, proxyPort) = _route();
    if (settings.lastfmEnabled) {
      final session = await store.read(TrackerSecretKeys.lastfmSessionKey);
      if (session != null && session.isNotEmpty) {
        final (apiKey, secret) = await _lastfmCredentials();
        try {
          await _bridge.lastfmNowPlaying(
            apiKey: apiKey,
            apiSecret: secret,
            sessionKey: session,
            artist: artist,
            title: cleanTitle,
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
            title: cleanTitle,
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
    final cleaned = await _cleanMetadata(artists.join(', '), title);
    final artist = cleaned.$1;
    final cleanTitle = cleaned.$2;
    final timestamp = (startedAtMs ~/ 1000).clamp(0, 4000000000);
    final store = ref.read(secretStoreProvider);
    final (mode, proxyPort) = _route();
    var queued = false;

    if (settings.lastfmEnabled) {
      final session = await store.read(TrackerSecretKeys.lastfmSessionKey);
      if (session != null && session.isNotEmpty) {
        final (apiKey, secret) = await _lastfmCredentials();
        try {
          await _bridge.lastfmScrobble(
            apiKey: apiKey,
            apiSecret: secret,
            sessionKey: session,
            artist: artist,
            title: cleanTitle,
            album: album,
            timestamp: timestamp,
            durationMs: BigInt.from(durationMs),
            mode: mode,
            socksPort: proxyPort,
          );
        } catch (_) {
          await _enqueue(kScrobbleLastfmAction, {
            'artist': artist,
            'title': cleanTitle,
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
            title: cleanTitle,
            album: album,
            timestamp: timestamp,
            durationMs: BigInt.from(durationMs),
            mode: mode,
            socksPort: proxyPort,
          );
        } catch (_) {
          await _enqueue(kScrobbleListenbrainzAction, {
            'artist': artist,
            'title': cleanTitle,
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

  static int _retryDelayMs(int attempts) =>
      ((60 * (1 << attempts.clamp(0, 5))).clamp(30, 1800)) * 1000;

  static String _shortError(Object error) {
    final text = '$error';
    return text.length <= 300 ? text : text.substring(0, 300);
  }

  /// Flushes pending offline scrobble actions; ListenBrainz listens are sent as one `import`
  /// batch, Last.fm entries individually, with exponential backoff on failure.
  Future<void> flushQueue() async {
    final db = ref.read(appDatabaseProvider);
    final rows = await db.pendingOfflineActions(limit: 100);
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
    final lbRows = <({int id, Map<String, dynamic> payload, int attempts})>[];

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
      if (action == kScrobbleListenbrainzAction) {
        lbRows.add((id: id, payload: payload, attempts: attempts));
        continue;
      }
      if (action != kScrobbleLastfmAction) {
        // Not a scrobble action: leave it for a future worker.
        continue;
      }
      final artist = payload['artist'] as String? ?? '';
      final title = payload['title'] as String? ?? '';
      final album = payload['album'] as String?;
      final timestamp = (payload['timestamp'] as num?)?.toInt() ?? 0;
      final durationMs = (payload['duration_ms'] as num?)?.toInt() ?? 0;
      try {
        final session = await store.read(TrackerSecretKeys.lastfmSessionKey);
        if (session == null || session.isEmpty) {
          throw StateError('Last.fm не настроен');
        }
        final (apiKey, secret) = await _lastfmCredentials();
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
        await db.markOfflineAction(id, status: 'done');
        sent++;
      } catch (error) {
        await db.markOfflineAction(
          id,
          status: 'pending',
          error: _shortError(error),
          retryDelayMs: _retryDelayMs(attempts),
        );
        failed++;
      }
    }

    if (lbRows.isNotEmpty) {
      final token = await store.read(TrackerSecretKeys.listenbrainzToken);
      try {
        if (token == null) throw StateError('ListenBrainz не настроен');
        final listensJson = jsonEncode([
          for (final row in lbRows)
            {
              'artist': row.payload['artist'] as String? ?? '',
              'title': row.payload['title'] as String? ?? '',
              'album': row.payload['album'] as String?,
              'timestamp': (row.payload['timestamp'] as num?)?.toInt() ?? 0,
              'duration_ms': (row.payload['duration_ms'] as num?)?.toInt() ?? 0,
            },
        ]);
        final count = await _bridge.listenbrainzSubmitBatch(
          token: token,
          listensJson: listensJson,
          mode: mode,
          socksPort: proxyPort,
        );
        for (final row in lbRows) {
          await db.markOfflineAction(row.id, status: 'done');
        }
        sent += count;
      } catch (error) {
        for (final row in lbRows) {
          await db.markOfflineAction(
            row.id,
            status: 'pending',
            error: _shortError(error),
            retryDelayMs: _retryDelayMs(row.attempts),
          );
        }
        failed += lbRows.length;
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

  /// Exports pending scrobble queue entries as JSON (no secrets).
  Future<String> exportQueueJson() async {
    final rows = await ref
        .read(appDatabaseProvider)
        .pendingOfflineActions(limit: 500);
    return jsonEncode([
      for (final row in rows)
        {
          'action_type': row['action_type'],
          'payload_json': row['payload_json'],
          'attempts': row['attempts'],
        },
    ]);
  }

  /// Imports pending scrobble queue entries produced by [exportQueueJson].
  Future<int> importQueueJson(String jsonText) async {
    final decoded = jsonDecode(jsonText);
    if (decoded is! List) throw const FormatException('ожидается JSON-массив');
    final db = ref.read(appDatabaseProvider);
    var imported = 0;
    for (final item in decoded) {
      if (item is! Map) continue;
      final action = item['action_type'] as String? ?? '';
      if (action != kScrobbleLastfmAction &&
          action != kScrobbleListenbrainzAction) {
        continue;
      }
      final payload = item['payload_json'];
      final payloadText = payload is String ? payload : jsonEncode(payload);
      final parsed = jsonDecode(payloadText);
      if (parsed is! Map) continue;
      await db.enqueueUniqueOfflineAction(action, payloadText);
      imported++;
    }
    await refreshStatus();
    state = state.copyWith(info: 'Импортировано в очередь: $imported');
    return imported;
  }

  /// Exports non-secret tracker switches and metadata rules.
  String exportConfigJson() {
    final settings = ref.read(appSettingsProvider);
    return jsonEncode({
      'schema_version': 1,
      'scrobble_enabled': settings.scrobbleEnabled,
      'lastfm_enabled': settings.lastfmEnabled,
      'listenbrainz_enabled': settings.listenbrainzEnabled,
      'rules_json': settings.scrobbleRulesJson,
    });
  }

  /// Imports non-secret tracker switches and metadata rules (credentials stay in secure storage).
  Future<void> importConfigJson(String jsonText) async {
    final decoded = jsonDecode(jsonText);
    if (decoded is! Map) throw const FormatException('ожидается JSON-объект');
    final current = ref.read(appSettingsProvider);
    final next = current.copyWith(
      scrobbleEnabled: decoded['scrobble_enabled'] != false,
      lastfmEnabled: decoded['lastfm_enabled'] == true,
      listenbrainzEnabled: decoded['listenbrainz_enabled'] == true,
      scrobbleRulesJson:
          decoded['rules_json'] as String? ?? current.scrobbleRulesJson,
    );
    await ref.read(appSettingsProvider.notifier).update(next);
    state = state.copyWith(
      scrobbleEnabled: next.scrobbleEnabled,
      lastfmEnabled: next.lastfmEnabled,
      listenbrainzEnabled: next.listenbrainzEnabled,
      info: 'Настройки трекеров импортированы',
    );
  }

  /// Last.fm `track.getSimilar` recommendations (uses saved or built-in public app keys).
  Future<List<rust.CanonicalTrack>> similarTracks(
    String artist,
    String title, {
    int limit = 20,
  }) async {
    final (apiKey, secret) = await _lastfmCredentials();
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
    final session = await store.read(TrackerSecretKeys.lastfmSessionKey);
    if (session == null || session.isEmpty) {
      state = state.copyWith(error: 'Last.fm не настроен');
      return;
    }
    final (apiKey, secret) = await _lastfmCredentials();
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
