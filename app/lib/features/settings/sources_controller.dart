import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
import '../../core/secret_store.dart';
import '../../src/rust/api.dart' as rust;
import '../vpn/vpn_controller.dart';
import 'web_login_page.dart';

/// Secret keys for built-in source credentials (stored only in secure storage).
class SourceSecretKeys {
  const SourceSecretKeys._();

  static const deezerArl = 'deezer.arl';
  static const qobuzToken = 'qobuz.token';
  static const qobuzEmail = 'qobuz.email';
  static const qobuzAppId = 'qobuz.app_id';
  static const qobuzAppSecret = 'qobuz.app_secret';
  static const monochromeSession = 'monochrome.session';
  static const monochromeServers = 'monochrome.servers';
}

/// Default cascade order of the Rust resolver (mirrors `sourcesStatusJson`).
const List<String> kDefaultCascadeOrder = [
  'relays',
  'deezer',
  'qobuz',
  'monochrome',
  'ytm',
  'yt_video',
  'soundcloud',
  'bandcamp',
  'jiosaavn',
  'muzofond',
  'audius',
  'preview',
];

class SourcesState {
  const SourcesState({
    this.loaded = false,
    this.busy = false,
    this.error,
    this.info,
    this.deezerLoggedIn = false,
    this.deezerName,
    this.deezerOffer,
    this.deezerPremium = false,
    this.deezerError,
    this.qobuzConfigured = false,
    this.qobuzEmail,
    this.monochromeConfigured = false,
    this.monochromeSessionConfigured = false,
    this.monochromeServers = const [],
    this.monochromeBaseUrl = '',
    this.jiosaavnEnabled = false,
    this.muzofondEnabled = false,
    this.audiusEnabled = false,
    this.relaysCount = 0,
    this.previewEnabled = false,
    this.cascadeOrder = kDefaultCascadeOrder,
    this.soundcloudEnabled = false,
    this.bandcampEnabled = false,
    this.rawStatus = const {},
  });

  final bool loaded;
  final bool busy;
  final String? error;
  final String? info;

  final bool deezerLoggedIn;
  final String? deezerName;
  final String? deezerOffer;
  final bool deezerPremium;
  final String? deezerError;

  final bool qobuzConfigured;
  final String? qobuzEmail;

  final bool monochromeConfigured;
  final bool monochromeSessionConfigured;
  final List<String> monochromeServers;
  final String monochromeBaseUrl;

  final bool jiosaavnEnabled;
  final bool muzofondEnabled;
  final bool audiusEnabled;
  final int relaysCount;
  final bool previewEnabled;
  final List<String> cascadeOrder;
  final bool soundcloudEnabled;
  final bool bandcampEnabled;
  final Map<String, dynamic> rawStatus;

  SourcesState copyWith({
    bool? loaded,
    bool? busy,
    String? error,
    bool clearError = false,
    String? info,
    bool clearInfo = false,
    bool? deezerLoggedIn,
    String? deezerName,
    bool clearDeezerName = false,
    String? deezerOffer,
    bool clearDeezerOffer = false,
    bool? deezerPremium,
    String? deezerError,
    bool clearDeezerError = false,
    bool? qobuzConfigured,
    String? qobuzEmail,
    bool clearQobuzEmail = false,
    bool? monochromeConfigured,
    bool? monochromeSessionConfigured,
    List<String>? monochromeServers,
    String? monochromeBaseUrl,
    bool? jiosaavnEnabled,
    bool? muzofondEnabled,
    bool? audiusEnabled,
    int? relaysCount,
    bool? previewEnabled,
    List<String>? cascadeOrder,
    bool? soundcloudEnabled,
    bool? bandcampEnabled,
    Map<String, dynamic>? rawStatus,
  }) {
    return SourcesState(
      loaded: loaded ?? this.loaded,
      busy: busy ?? this.busy,
      error: clearError ? null : (error ?? this.error),
      info: clearInfo ? null : (info ?? this.info),
      deezerLoggedIn: deezerLoggedIn ?? this.deezerLoggedIn,
      deezerName: clearDeezerName ? null : (deezerName ?? this.deezerName),
      deezerOffer: clearDeezerOffer ? null : (deezerOffer ?? this.deezerOffer),
      deezerPremium: deezerPremium ?? this.deezerPremium,
      deezerError: clearDeezerError ? null : (deezerError ?? this.deezerError),
      qobuzConfigured: qobuzConfigured ?? this.qobuzConfigured,
      qobuzEmail: clearQobuzEmail ? null : (qobuzEmail ?? this.qobuzEmail),
      monochromeConfigured: monochromeConfigured ?? this.monochromeConfigured,
      monochromeSessionConfigured:
          monochromeSessionConfigured ?? this.monochromeSessionConfigured,
      monochromeServers: monochromeServers ?? this.monochromeServers,
      monochromeBaseUrl: monochromeBaseUrl ?? this.monochromeBaseUrl,
      jiosaavnEnabled: jiosaavnEnabled ?? this.jiosaavnEnabled,
      muzofondEnabled: muzofondEnabled ?? this.muzofondEnabled,
      audiusEnabled: audiusEnabled ?? this.audiusEnabled,
      relaysCount: relaysCount ?? this.relaysCount,
      previewEnabled: previewEnabled ?? this.previewEnabled,
      cascadeOrder: cascadeOrder ?? this.cascadeOrder,
      soundcloudEnabled: soundcloudEnabled ?? this.soundcloudEnabled,
      bandcampEnabled: bandcampEnabled ?? this.bandcampEnabled,
      rawStatus: rawStatus ?? this.rawStatus,
    );
  }
}

class SourcesController extends Notifier<SourcesState> {
  late CoreBridge _bridge;
  late SecretStore _secrets;
  bool _loading = false;
  String? _deezerArl;
  bool _pendingVpnRetry = false;
  bool _deezerRetryInFlight = false;

  static final RegExp _whitespaceOrControl = RegExp(r'[\s\x00-\x1F\x7F]');
  static final RegExp _qobuzAppIdPattern = RegExp(r'^\d{9}$');
  static final RegExp _qobuzAppSecretPattern = RegExp(r'^[0-9a-f]{32}$');
  static final RegExp _monochromeSessionPattern = RegExp(
    r'^\d{10}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}$',
  );

  @override
  SourcesState build() {
    _bridge = ref.watch(coreBridgeProvider);
    _secrets = ref.watch(secretStoreProvider);
    ref.listen<VpnUiState>(vpnControllerProvider, (previous, next) {
      final wasRunning = previous?.isRunning ?? false;
      if (!wasRunning && next.isRunning) {
        _pendingVpnRetry = true;
        unawaited(_maybeRetryDeezer());
      }
    });
    return const SourcesState();
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    if (vpn.isRunning) return (rust.VpnMode.auto, vpn.status.proxyPort);
    return (rust.VpnMode.directOnly, null);
  }

  /// Runs a deferred Deezer restore once the controller is idle and the proxy is up.
  Future<void> _maybeRetryDeezer() async {
    if (!_pendingVpnRetry || _deezerRetryInFlight) return;
    if (_loading || state.busy) return;
    _pendingVpnRetry = false;
    final arl = _deezerArl?.trim() ?? '';
    if (arl.isEmpty || state.deezerLoggedIn) return;
    _deezerRetryInFlight = true;
    try {
      await _retryDeezerRestore(arl);
    } finally {
      _deezerRetryInFlight = false;
      if (_pendingVpnRetry) unawaited(_maybeRetryDeezer());
    }
  }

  /// Retries restoring the stored Deezer session with the current VPN route. Keeps
  /// [_deezerArl] even on route/proxy/network errors so a later VPN start can retry again.
  Future<void> _retryDeezerRestore(String arl) async {
    final (mode, socksPort) = _route();
    try {
      final account = await _bridge.deezerLogin(
        arl: arl,
        mode: mode,
        socksPort: socksPort,
      );
      String? raw;
      try {
        raw = _bridge.sourcesStatusJson();
      } catch (error) {
        debugPrint(
          'OmniMusic: sources status refresh skipped after Deezer retry '
          '(${error.runtimeType})',
        );
        final message = _decodeError(error);
        state = state.copyWith(error: 'Статус источников: $message');
      }
      if (raw != null) _applyStatus(raw);
      final accountMap = _decodeMap(account);
      final offer = _stringOrNull(accountMap?['offer']) ?? state.deezerOffer;
      final suffix = (offer != null && offer.isNotEmpty) ? ' ($offer)' : '';
      state = state.copyWith(
        clearDeezerError: true,
        info: state.error == null ? 'Deezer: вход выполнен$suffix' : null,
      );
    } catch (error) {
      final message = _decodeError(error);
      debugPrint(
        'OmniMusic: Deezer restore retry failed (${error.runtimeType})',
      );
      state = state.copyWith(deezerError: message);
    }
  }

  static bool _isSafeToken(String value) =>
      value.isNotEmpty &&
      value.length <= 512 &&
      !_whitespaceOrControl.hasMatch(value);

  static bool _isValidQobuzEmail(String value) =>
      value.isEmpty ||
      (value.length <= 320 &&
          !_whitespaceOrControl.hasMatch(value) &&
          value.contains('@'));

  static ({
    String token,
    String email,
    String appId,
    String appSecret,
    bool invalid,
  })
  _sanitizeQobuz({
    required String token,
    required String email,
    required String appId,
    required String appSecret,
  }) {
    final hasAny =
        token.isNotEmpty ||
        email.isNotEmpty ||
        appId.isNotEmpty ||
        appSecret.isNotEmpty;
    if (!hasAny) {
      return (token: '', email: '', appId: '', appSecret: '', invalid: false);
    }
    final valid =
        _isSafeToken(token) &&
        _isValidQobuzEmail(email) &&
        _qobuzAppIdPattern.hasMatch(appId) &&
        _qobuzAppSecretPattern.hasMatch(appSecret);
    if (!valid) {
      return (token: '', email: '', appId: '', appSecret: '', invalid: true);
    }
    return (
      token: token,
      email: email,
      appId: appId,
      appSecret: appSecret,
      invalid: false,
    );
  }

  static ({String session, List<String> servers, List<String> warnings})
  _sanitizeMonochrome({required String session, required String serversJson}) {
    final warnings = <String>[];
    var cleanSession = session;
    if (cleanSession.isNotEmpty &&
        !_monochromeSessionPattern.hasMatch(cleanSession)) {
      cleanSession = '';
      warnings.add(
        'Monochrome: сохранённая сессия повреждена — требуется повторный ввод',
      );
    }
    var servers = const <String>[];
    final trimmedJson = serversJson.trim();
    if (trimmedJson.isNotEmpty) {
      Object? decoded;
      var decodedOk = true;
      try {
        decoded = jsonDecode(trimmedJson);
      } catch (error) {
        debugPrint(
          'OmniMusic: monochrome servers JSON decode failed '
          '(${error.runtimeType})',
        );
        decodedOk = false;
      }
      if (!decodedOk || decoded is! List) {
        warnings.add(
          'Monochrome: список relay-серверов повреждён — используется пустой список',
        );
      } else {
        servers = _sanitizeMonochromeServersList(decoded);
      }
    }
    return (session: cleanSession, servers: servers, warnings: warnings);
  }

  static List<String> _sanitizeMonochromeServersList(Iterable<Object?> raw) {
    final seen = <String>{};
    final out = <String>[];
    for (final item in raw) {
      if (item is! String) continue;
      final value = item.trim();
      if (value.isEmpty) continue;
      final uri = Uri.tryParse(value);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty) {
        continue;
      }
      if (!seen.add(value)) continue;
      out.add(value);
      if (out.length >= 10) break;
    }
    return out;
  }

  Future<String> _readSecret(String key) async {
    try {
      return (await _secrets.read(key)) ?? '';
    } catch (error) {
      debugPrint(
        'OmniMusic: source secret read skipped (${error.runtimeType})',
      );
      return '';
    }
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

  /// Loads once; subsequent calls are no-ops while loaded or in flight.
  Future<void> ensureLoaded() async {
    if (state.loaded || _loading) return;
    await load();
  }

  /// Reads stored credentials, sanitizes each source independently, pushes them into the
  /// Rust registry, optionally restores the Deezer session and applies the returned status.
  /// A poisoned secret is dropped with a visible warning and never blocks other sources.
  Future<void> load() async {
    if (_loading) return;
    _loading = true;
    state = state.copyWith(busy: true, clearError: true, clearInfo: true);
    try {
      final qobuzTokenRaw = await _readSecret(SourceSecretKeys.qobuzToken);
      final qobuzEmailRaw = await _readSecret(SourceSecretKeys.qobuzEmail);
      final qobuzAppIdRaw = await _readSecret(SourceSecretKeys.qobuzAppId);
      final qobuzAppSecretRaw = await _readSecret(
        SourceSecretKeys.qobuzAppSecret,
      );
      final monochromeSessionRaw = await _readSecret(
        SourceSecretKeys.monochromeSession,
      );
      final monochromeServersRaw = await _readSecret(
        SourceSecretKeys.monochromeServers,
      );
      final deezerArlRaw = await _readSecret(SourceSecretKeys.deezerArl);

      final warnings = <String>[];
      final qobuz = _sanitizeQobuz(
        token: qobuzTokenRaw,
        email: qobuzEmailRaw,
        appId: qobuzAppIdRaw,
        appSecret: qobuzAppSecretRaw,
      );
      if (qobuz.invalid) {
        warnings.add(
          'Qobuz: сохранённые данные повреждены — требуется повторный вход',
        );
      }
      final monochrome = _sanitizeMonochrome(
        session: monochromeSessionRaw,
        serversJson: monochromeServersRaw,
      );
      warnings.addAll(monochrome.warnings);

      final arl = deezerArlRaw.trim();
      _deezerArl = arl.isEmpty ? null : arl;

      String? raw;
      String? configureError;
      try {
        raw = await _bridge.sourcesConfigure(
          qobuzToken: qobuz.token,
          qobuzEmail: qobuz.email,
          qobuzAppId: qobuz.appId,
          qobuzAppSecret: qobuz.appSecret,
          monochromeSession: monochrome.session,
          monochromeServersJson: jsonEncode(monochrome.servers),
          deezerArl: arl,
        );
      } catch (error) {
        configureError = 'Настройка источников: ${_decodeError(error)}';
      }

      String? deezerError;
      if (arl.isNotEmpty) {
        final (mode, socksPort) = _route();
        try {
          await _bridge.deezerLogin(arl: arl, mode: mode, socksPort: socksPort);
          try {
            final refreshed = _bridge.sourcesStatusJson();
            if (refreshed.trim().isNotEmpty) raw = refreshed;
          } catch (error) {
            debugPrint(
              'OmniMusic: sources status refresh failed after Deezer login '
              '(${error.runtimeType})',
            );
            warnings.add('Статус источников: ${_decodeError(error)}');
          }
        } catch (error) {
          deezerError = _decodeError(error);
        }
      }

      state = state.copyWith(loaded: true, busy: false);
      if (raw != null) {
        _applyStatus(raw);
      }
      if (deezerError != null) {
        state = state.copyWith(deezerError: deezerError);
      }
      final errors = <String>[?configureError, ...warnings, ?state.error];
      if (errors.isNotEmpty) {
        state = state.copyWith(error: errors.join('; '));
      }
    } catch (error) {
      state = state.copyWith(
        busy: false,
        loaded: true,
        error: 'Настройка источников: ${_decodeError(error)}',
        clearInfo: true,
      );
    } finally {
      _loading = false;
      if (_pendingVpnRetry) unawaited(_maybeRetryDeezer());
    }
  }

  Future<void> refreshStatus() async {
    state = state.copyWith(clearError: true);
    try {
      final raw = _bridge.sourcesStatusJson();
      _applyStatus(raw);
    } catch (error) {
      debugPrint(
        'OmniMusic: sources status refresh failed (${error.runtimeType})',
      );
      state = state.copyWith(
        error: 'Статус источников: ${_decodeError(error)}',
      );
    }
  }

  Future<void> loginDeezer(String arl) async {
    if (state.busy) return;
    final clean = arl.trim();
    if (clean.isEmpty) {
      state = state.copyWith(error: 'Введите ARL cookie', clearInfo: true);
      return;
    }
    state = state.copyWith(busy: true, clearError: true, clearInfo: true);
    try {
      final (mode, socksPort) = _route();
      final account = await _bridge.deezerLogin(
        arl: clean,
        mode: mode,
        socksPort: socksPort,
      );
      _deezerArl = clean;
      await _secrets.write(SourceSecretKeys.deezerArl, clean);
      final accountMap = _decodeMap(account);
      await refreshStatus();
      final offer = _stringOrNull(accountMap?['offer']) ?? state.deezerOffer;
      final suffix = (offer != null && offer.isNotEmpty) ? ' ($offer)' : '';
      state = state.copyWith(
        busy: false,
        info: state.error == null ? 'Deezer: вход выполнен$suffix' : null,
      );
    } catch (error) {
      state = state.copyWith(
        busy: false,
        error: 'Deezer: ${_decodeError(error)}',
      );
    }
  }

  /// Entry point for the WebView/manual login form: validates [arl] through the Rust
  /// core (and persists it only on success). Returns a user-facing error or `null`.
  Future<String?> loginDeezerFromForm(String arl) async {
    if (state.busy) return 'Подождите: уже выполняется вход';
    await loginDeezer(arl);
    final error = state.error;
    if (error != null && error.isNotEmpty) return error;
    return state.deezerLoggedIn ? null : 'Deezer: вход не выполнен';
  }

  Future<void> logoutDeezer() async {
    if (state.busy) return;
    state = state.copyWith(busy: true, clearError: true, clearInfo: true);
    try {
      _deezerArl = null;
      await _secrets.delete(SourceSecretKeys.deezerArl);
      await _clearWebLoginCookies();
      final raw = _bridge.deezerLogout();
      _applyStatus(raw);
      state = state.copyWith(
        busy: false,
        info: state.error == null ? 'Deezer: выход выполнен' : null,
      );
    } catch (error) {
      state = state.copyWith(
        busy: false,
        error: 'Deezer: ${_decodeError(error)}',
      );
    }
  }

  Future<void> loginQobuz(String email, String password) async {
    if (state.busy) return;
    final cleanEmail = email.trim();
    if (cleanEmail.isEmpty || password.isEmpty) {
      state = state.copyWith(
        error: 'Введите email и пароль Qobuz',
        clearInfo: true,
      );
      return;
    }
    state = state.copyWith(busy: true, clearError: true, clearInfo: true);
    try {
      final (mode, socksPort) = _route();
      final raw = await _bridge.qobuzLogin(
        email: cleanEmail,
        password: password,
        mode: mode,
        socksPort: socksPort,
      );
      await _persistQobuzCredentials(raw, fallbackEmail: cleanEmail);
      await refreshStatus();
      state = state.copyWith(
        busy: false,
        info: state.error == null ? 'Qobuz: вход выполнен' : null,
      );
    } catch (error) {
      state = state.copyWith(
        busy: false,
        error: 'Qobuz: ${_decodeError(error)}',
      );
    }
  }

  Future<void> loginQobuzToken(String token) async {
    if (state.busy) return;
    final clean = token.trim();
    if (clean.isEmpty) {
      state = state.copyWith(error: 'Введите токен Qobuz', clearInfo: true);
      return;
    }
    state = state.copyWith(busy: true, clearError: true, clearInfo: true);
    try {
      final (mode, socksPort) = _route();
      final raw = await _bridge.qobuzLoginToken(
        token: clean,
        mode: mode,
        socksPort: socksPort,
      );
      await _persistQobuzCredentials(
        raw,
        fallbackEmail: state.qobuzEmail ?? '',
      );
      await refreshStatus();
      state = state.copyWith(
        busy: false,
        info: state.error == null ? 'Qobuz: вход по токену выполнен' : null,
      );
    } catch (error) {
      state = state.copyWith(
        busy: false,
        error: 'Qobuz: ${_decodeError(error)}',
      );
    }
  }

  /// Entry point for the Qobuz WebView/manual login form: validates the captured
  /// `user_auth_token`, persists the issued credentials and returns an error or `null`.
  Future<String?> loginQobuzTokenFromForm(String token) async {
    if (state.busy) return 'Подождите: уже выполняется вход';
    await loginQobuzToken(token);
    final error = state.error;
    if (error != null && error.isNotEmpty) return error;
    return state.qobuzConfigured ? null : 'Qobuz: вход не выполнен';
  }

  Future<void> logoutQobuz() async {
    if (state.busy) return;
    state = state.copyWith(busy: true, clearError: true, clearInfo: true);
    try {
      for (final key in const [
        SourceSecretKeys.qobuzToken,
        SourceSecretKeys.qobuzEmail,
        SourceSecretKeys.qobuzAppId,
        SourceSecretKeys.qobuzAppSecret,
      ]) {
        await _secrets.delete(key);
      }
      await _clearWebLoginCookies();
      final raw = _bridge.qobuzLogout();
      _applyStatus(raw);
      state = state.copyWith(
        busy: false,
        info: state.error == null ? 'Qobuz: выход выполнен' : null,
      );
    } catch (error) {
      state = state.copyWith(
        busy: false,
        error: 'Qobuz: ${_decodeError(error)}',
      );
    }
  }

  /// Saves the Monochrome session and relay server list while keeping existing
  /// Deezer/Qobuz credentials intact. Secrets are persisted only after the Rust core
  /// accepts the configuration.
  Future<void> saveMonochrome({
    required String session,
    required String serversText,
  }) async {
    if (state.busy) return;
    final cleanSession = session.trim();
    final servers = parseServers(serversText);
    final encodedServers = jsonEncode(servers);
    state = state.copyWith(busy: true, clearError: true, clearInfo: true);
    try {
      final qobuzTokenRaw = await _readSecret(SourceSecretKeys.qobuzToken);
      final qobuzEmailRaw = await _readSecret(SourceSecretKeys.qobuzEmail);
      final qobuzAppIdRaw = await _readSecret(SourceSecretKeys.qobuzAppId);
      final qobuzAppSecretRaw = await _readSecret(
        SourceSecretKeys.qobuzAppSecret,
      );
      final deezerArlRaw = await _readSecret(SourceSecretKeys.deezerArl);
      final qobuz = _sanitizeQobuz(
        token: qobuzTokenRaw,
        email: qobuzEmailRaw,
        appId: qobuzAppIdRaw,
        appSecret: qobuzAppSecretRaw,
      );
      final deezerArl = deezerArlRaw.trim();
      final raw = await _bridge.sourcesConfigure(
        qobuzToken: qobuz.token,
        qobuzEmail: qobuz.email,
        qobuzAppId: qobuz.appId,
        qobuzAppSecret: qobuz.appSecret,
        monochromeSession: cleanSession,
        monochromeServersJson: encodedServers,
        deezerArl: deezerArl,
      );
      if (cleanSession.isEmpty) {
        await _secrets.delete(SourceSecretKeys.monochromeSession);
      } else {
        await _secrets.write(SourceSecretKeys.monochromeSession, cleanSession);
      }
      await _secrets.write(SourceSecretKeys.monochromeServers, encodedServers);
      if (raw.trim().isNotEmpty) {
        _applyStatus(raw);
      } else {
        await refreshStatus();
      }
      state = state.copyWith(
        busy: false,
        info: state.error == null ? 'Monochrome: настройки сохранены' : null,
      );
    } catch (error) {
      state = state.copyWith(
        busy: false,
        error: 'Monochrome: ${_decodeError(error)}',
      );
    }
  }

  /// Splits the relay server textarea into trimmed, non-empty, unique URLs.
  static List<String> parseServers(String text) {
    final seen = <String>{};
    final out = <String>[];
    for (final part in text.split(RegExp(r'[\r\n,]+'))) {
      final value = part.trim();
      if (value.isEmpty) continue;
      if (seen.add(value)) out.add(value);
    }
    return out;
  }

  /// Deezer Flow needs a logged-in account; the message guides users to Settings.
  Future<List<rust.CanonicalTrack>> loadFlowTracks({int limit = 25}) async {
    if (!state.deezerLoggedIn) {
      await refreshStatus();
    }
    if (!state.deezerLoggedIn) {
      throw StateError('Deezer: войдите в аккаунт в настройках источников');
    }
    final (mode, socksPort) = _route();
    return _bridge.deezerFlowTracks(
      limit: limit,
      mode: mode,
      socksPort: socksPort,
    );
  }

  Future<List<rust.CanonicalTrack>> loadCharts() async {
    final (mode, socksPort) = _route();
    return _bridge.catalogCharts(mode: mode, socksPort: socksPort);
  }

  Future<void> _persistQobuzCredentials(
    String raw, {
    required String fallbackEmail,
  }) async {
    final map = _decodeMap(raw);
    if (map == null) {
      throw const FormatException('Qobuz вернул некорректный ответ');
    }
    final token = _stringOrNull(map['token']);
    if (token == null) {
      throw const FormatException('Qobuz не вернул токен');
    }
    final email = _stringOrNull(map['email']) ?? fallbackEmail;
    final appId = _stringOrNull(map['app_id']) ?? '';
    final appSecret = _stringOrNull(map['app_secret']) ?? '';
    await _secrets.write(SourceSecretKeys.qobuzToken, token);
    await _secrets.write(SourceSecretKeys.qobuzEmail, email);
    await _secrets.write(SourceSecretKeys.qobuzAppId, appId);
    await _secrets.write(SourceSecretKeys.qobuzAppSecret, appSecret);
  }

  void _applyStatus(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      state = state.copyWith(error: 'Источники: пустой ответ статуса');
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (error) {
      debugPrint(
        'OmniMusic: sources status JSON decode failed (${error.runtimeType})',
      );
      state = state.copyWith(error: 'Источники: некорректный статус');
      return;
    }
    if (decoded is! Map) {
      state = state.copyWith(error: 'Источники: некорректный статус');
      return;
    }
    final map = decoded.cast<String, dynamic>();
    final deezer = _decodeMap(map['deezer']);
    final qobuz = _decodeMap(map['qobuz']);
    final monochrome = _decodeMap(map['monochrome']);
    final jiosaavn = _decodeMap(map['jiosaavn']);
    final muzofond = _decodeMap(map['muzofond']);
    final audius = _decodeMap(map['audius']);
    final soundcloud = _decodeMap(map['soundcloud']);
    final bandcamp = _decodeMap(map['bandcamp']);
    final relays = _decodeMap(map['relays']);
    final preview = _decodeMap(map['preview']);
    final cascade = _decodeStringList(map['cascade_order']);
    final deezerName = _stringOrNull(deezer?['name']);
    final deezerOffer = _stringOrNull(deezer?['offer']);
    final deezerError = _stringOrNull(deezer?['error']);
    final qobuzEmail = _stringOrNull(qobuz?['email']);
    final monoBaseUrl = _stringOrNull(monochrome?['base_url']);
    state = state.copyWith(
      rawStatus: map,
      cascadeOrder: cascade.isEmpty ? state.cascadeOrder : cascade,
      deezerLoggedIn: _asBool(deezer?['logged_in']),
      deezerName: deezerName,
      clearDeezerName: deezerName == null,
      deezerOffer: deezerOffer,
      clearDeezerOffer: deezerOffer == null,
      deezerPremium: _asBool(deezer?['premium']),
      deezerError: deezerError,
      clearDeezerError: deezerError == null,
      qobuzConfigured: _asBool(qobuz?['configured']),
      qobuzEmail: qobuzEmail,
      clearQobuzEmail: qobuzEmail == null,
      monochromeConfigured: _asBool(monochrome?['configured']),
      monochromeSessionConfigured: _asBool(monochrome?['session_configured']),
      monochromeServers: _decodeStringList(monochrome?['servers']),
      monochromeBaseUrl: monoBaseUrl ?? state.monochromeBaseUrl,
      jiosaavnEnabled: _asBool(jiosaavn?['enabled']),
      muzofondEnabled: _asBool(muzofond?['enabled']),
      audiusEnabled: _asBool(audius?['enabled']),
      relaysCount: _asInt(relays?['count']),
      previewEnabled: _asBool(preview?['enabled']),
      soundcloudEnabled: _asBool(soundcloud?['enabled']),
      bandcampEnabled: _asBool(bandcamp?['enabled']),
    );
  }

  static Map<String, dynamic>? _decodeMap(Object? raw) {
    if (raw == null) return null;
    if (raw is Map) {
      return {
        for (final entry in raw.entries) entry.key.toString(): entry.value,
      };
    }
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return null;
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          return {
            for (final entry in decoded.entries)
              entry.key.toString(): entry.value,
          };
        }
      } catch (error) {
        debugPrint(
          'OmniMusic: source payload JSON decode failed (${error.runtimeType})',
        );
        return null;
      }
    }
    return null;
  }

  static List<String> _decodeStringList(Object? raw) {
    if (raw is! List) return const [];
    final out = <String>[];
    for (final item in raw) {
      if (item == null) continue;
      final value = item.toString().trim();
      if (value.isNotEmpty) out.add(value);
    }
    return out;
  }

  static String? _stringOrNull(Object? raw) {
    if (raw == null) return null;
    final value = raw.toString().trim();
    return value.isEmpty ? null : value;
  }

  static bool _asBool(Object? raw) => raw == true;

  static int _asInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim()) ?? 0;
    return 0;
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

final sourcesControllerProvider =
    NotifierProvider<SourcesController, SourcesState>(SourcesController.new);
