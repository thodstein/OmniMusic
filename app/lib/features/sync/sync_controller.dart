import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_settings.dart';
import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../core/secret_store.dart';
import '../../src/rust/api.dart' as rust;
import '../player/player_controller.dart';
import '../vpn/vpn_controller.dart';

class SyncState {
  const SyncState({
    this.session,
    this.snapshot,
    this.lanState,
    this.clock,
    this.discoveredPeers = const [],
    this.lanAddress,
    this.jamActive = false,
    this.backupEnvelope = '',
    this.backupPlain = '',
    this.tlsMode,
    this.tlsPin,
    this.tlsProbe,
    this.lanPairing,
    this.peerPairing,
    this.lanTls = false,
    this.lanRunning = false,
    this.busy = false,
    this.error,
    this.info,
    this.lastSyncedAtMs,
    this.pendingSync = false,
    this.autoSyncStatus,
    this.lastAutoSyncError,
  });

  final rust.SyncSession? session;
  final rust.EncryptedSnapshot? snapshot;
  final rust.LanPlaybackState? lanState;
  final rust.ClockSync? clock;
  final List<String> discoveredPeers;
  final String? lanAddress;
  final bool jamActive;
  final String backupEnvelope;
  final String backupPlain;

  /// Sync server TLS mode: null/`system`, `pinned` or `self_signed`.
  final String? tlsMode;

  /// SPKI SHA-256 pin (hex, colons optional) for `pinned`/`self_signed`.
  final String? tlsPin;

  /// Last TLS probe result (certificate JSON or `none`).
  final String? tlsProbe;

  /// Own LAN server pairing payload JSON (peerId, lanToken, certFingerprint).
  final String? lanPairing;

  /// Pairing payload of the remote LAN host we are connecting to.
  final String? peerPairing;

  /// Whether the own LAN server was started with TLS.
  final bool lanTls;

  /// Whether the LAN server is currently running.
  final bool lanRunning;
  final bool busy;
  final String? error;
  final String? info;

  /// Wall-clock time (ms) of the last successful pull/push sync (manual or automatic).
  final int? lastSyncedAtMs;

  /// True when there are unsynced local changes or the last push failed (offline queue).
  final bool pendingSync;

  /// Short human-readable status of the auto-sync loop.
  final String? autoSyncStatus;

  /// Error message of the last failed automatic sync attempt.
  final String? lastAutoSyncError;

  SyncState copyWith({
    rust.SyncSession? session,
    rust.EncryptedSnapshot? snapshot,
    rust.LanPlaybackState? lanState,
    rust.ClockSync? clock,
    List<String>? discoveredPeers,
    String? lanAddress,
    bool clearLanAddress = false,
    bool? jamActive,
    String? backupEnvelope,
    String? backupPlain,
    String? tlsMode,
    String? tlsPin,
    String? tlsProbe,
    String? lanPairing,
    String? peerPairing,
    bool clearPeerPairing = false,
    bool? lanTls,
    bool? lanRunning,
    bool? busy,
    String? error,
    String? info,
    int? lastSyncedAtMs,
    bool? pendingSync,
    String? autoSyncStatus,
    String? lastAutoSyncError,
    bool clearLastAutoSyncError = false,
  }) => SyncState(
    session: session ?? this.session,
    snapshot: snapshot ?? this.snapshot,
    lanState: lanState ?? this.lanState,
    clock: clock ?? this.clock,
    discoveredPeers: discoveredPeers ?? this.discoveredPeers,
    lanAddress: clearLanAddress ? null : (lanAddress ?? this.lanAddress),
    jamActive: jamActive ?? this.jamActive,
    backupEnvelope: backupEnvelope ?? this.backupEnvelope,
    backupPlain: backupPlain ?? this.backupPlain,
    tlsMode: tlsMode ?? this.tlsMode,
    tlsPin: tlsPin ?? this.tlsPin,
    tlsProbe: tlsProbe ?? this.tlsProbe,
    lanPairing: lanPairing ?? this.lanPairing,
    peerPairing: clearPeerPairing ? null : (peerPairing ?? this.peerPairing),
    lanTls: lanTls ?? this.lanTls,
    lanRunning: lanRunning ?? this.lanRunning,
    busy: busy ?? this.busy,
    error: error,
    info: info ?? this.info,
    lastSyncedAtMs: lastSyncedAtMs ?? this.lastSyncedAtMs,
    pendingSync: pendingSync ?? this.pendingSync,
    autoSyncStatus: autoSyncStatus ?? this.autoSyncStatus,
    lastAutoSyncError: clearLastAutoSyncError
        ? null
        : (lastAutoSyncError ?? this.lastAutoSyncError),
  );
}

class SyncController extends Notifier<SyncState> {
  static const _kLastPushAtMs = 'sync.lastPushAtMs';
  static const _kLastPullAtMs = 'sync.lastPullAtMs';
  static const _kLastSyncedAtMs = 'sync.lastSyncedAtMs';
  static const _kLastPushMaxUpdatedAtMs = 'sync.lastPushMaxUpdatedAtMs';
  static const _kLastPushCount = 'sync.lastPushCount';
  static const _kLastPushDigest = 'sync.lastPushDigest';
  static const _kPendingSync = 'sync.pending';
  static const _kLastAutoSyncError = 'sync.lastAutoSyncError';

  late CoreBridge _bridge;
  late SecretStore _secrets;
  Timer? _autoSyncTimer;
  int _autoSyncGeneration = 0;
  Future<bool>? _inFlight;
  String? _savedServerUrl;
  String? _savedUsername;
  String? _savedPassword;
  String? _lastPushDigest;
  bool _persistedPending = false;
  Future<void>? _metaLoad;

  @override
  SyncState build() {
    _bridge = ref.watch(coreBridgeProvider);
    _secrets = ref.watch(secretStoreProvider);
    ref.listen<AppSettingsState>(appSettingsProvider, (previous, next) {
      if (previous?.autoSyncEnabled != next.autoSyncEnabled ||
          previous?.autoSyncIntervalMinutes != next.autoSyncIntervalMinutes) {
        unawaited(startAutoSyncTimer());
      }
    });
    ref.onDispose(() {
      _jamTimer?.cancel();
      _jamTimer = null;
      _autoSyncGeneration++;
      _autoSyncTimer?.cancel();
      _autoSyncTimer = null;
    });
    final meta = _ensureMetaLoaded();
    unawaited(
      meta.then((_) {
        if (!ref.mounted) return;
        if (ref.read(appSettingsProvider).autoSyncEnabled) {
          unawaited(startAutoSyncTimer());
        }
      }),
    );
    return const SyncState();
  }

  Future<void> _ensureMetaLoaded() => _metaLoad ??= _restoreAutoSyncMeta();

  Future<void> _restoreAutoSyncMeta() async {
    try {
      final db = ref.read(appDatabaseProvider);
      final lastPush = _decodeIntSetting(await db.getSetting(_kLastPushAtMs));
      final lastPull = _decodeIntSetting(await db.getSetting(_kLastPullAtMs));
      final lastSynced = _decodeIntSetting(
        await db.getSetting(_kLastSyncedAtMs),
      );
      final digest = _decodeStringSetting(
        await db.getSetting(_kLastPushDigest),
      );
      final pending = _decodeBoolSetting(await db.getSetting(_kPendingSync));
      final lastError = _decodeStringSetting(
        await db.getSetting(_kLastAutoSyncError),
      );
      _lastPushDigest = digest;
      _persistedPending = pending;
      if (!ref.mounted) return;
      final hasChanges = await _hasLocalChanges();
      if (!ref.mounted) return;
      state = state.copyWith(
        lastSyncedAtMs: lastSynced ?? lastPush ?? lastPull,
        pendingSync: pending || hasChanges,
        clearLastAutoSyncError: lastError == null,
        lastAutoSyncError: lastError,
      );
    } catch (error) {
      // Persisted sync metadata is best-effort; defaults keep auto-sync usable.
      if (ref.mounted) {
        debugPrint(
          'OmniMusic: sync metadata restore skipped: ${error.runtimeType}',
        );
      }
    }
  }

  int? _decodeIntSetting(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is num) return decoded.toInt();
      if (decoded is String) return int.tryParse(decoded.trim());
    } on FormatException {
      return int.tryParse(raw.trim());
    }
    return null;
  }

  bool _decodeBoolSetting(String? raw) {
    if (raw == null || raw.trim().isEmpty) return false;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is bool) return decoded;
      if (decoded is num) return decoded != 0;
      if (decoded is String) return decoded.trim() == 'true';
    } on FormatException {
      return raw.trim() == 'true';
    }
    return false;
  }

  String? _decodeStringSetting(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is String) return decoded.trim().isEmpty ? null : decoded;
    } on FormatException {
      final plain = raw.trim();
      return plain.isEmpty ? null : plain;
    }
    final plain = raw.trim();
    return plain.isEmpty ? null : plain;
  }

  Future<void> _writeSetting(String key, Object? value) async {
    try {
      await ref.read(appDatabaseProvider).setSetting(key, jsonEncode(value));
    } catch (error) {
      // Settings persistence is best-effort; the in-memory state still applies.
      debugPrint(
        'OmniMusic: sync setting persist skipped: ${error.runtimeType}',
      );
    }
  }

  /// Stable FNV-1a 64-bit digest (16-char hex) over sorted sync documents, covering the
  /// payload too so edits within the same millisecond are still detected.
  static String _digestDocuments(List<rust.SyncDocument> docs) {
    final entries = <String>[
      for (final doc in docs)
        '${doc.collection}|${doc.entityId}|${doc.updatedAtMs}|'
            '${doc.deleted ? 1 : 0}|${doc.payloadJson}',
    ]..sort();
    final mask = (BigInt.one << 64) - BigInt.one;
    var hash = BigInt.parse('cbf29ce484222325', radix: 16);
    final prime = BigInt.parse('100000001b3', radix: 16);
    for (final entry in entries) {
      for (final byte in utf8.encode(entry)) {
        hash = (hash ^ BigInt.from(byte)) & mask;
        hash = (hash * prime) & mask;
      }
      // Separator byte keeps concatenated entries unambiguous.
      hash = (hash ^ BigInt.from(0x0a)) & mask;
      hash = (hash * prime) & mask;
    }
    return hash.toRadixString(16).padLeft(16, '0');
  }

  /// Stored `sync_documents` merged (LWW) with live documents derived from the library
  /// tables (playlists, playlist tracks, favorites, theme) so real local edits are synced.
  Future<List<rust.SyncDocument>> _collectCurrentDocuments() async {
    final db = ref.read(appDatabaseProvider);
    final stored = await db.syncDocuments();
    final live = await db.collectLocalSyncDocuments();
    return _bridge.syncMergeDocuments(local: stored, remote: live);
  }

  /// Persists the merged documents into `sync_documents` and returns them.
  Future<List<rust.SyncDocument>> _collectAndPersistDocuments() async {
    final db = ref.read(appDatabaseProvider);
    final docs = await _collectCurrentDocuments();
    for (final doc in docs) {
      await db.upsertSyncDocument(
        doc.collection,
        doc.entityId,
        doc.payloadJson,
        updatedAtMs: doc.updatedAtMs.toInt(),
        deleted: doc.deleted,
      );
    }
    return docs;
  }

  /// Records a successful push: digest, legacy max/count snapshot, timestamps and queue flag.
  Future<void> _recordPushSuccess(
    List<rust.SyncDocument> docs,
    int nowMs, {
    bool clearVisibleError = true,
  }) async {
    final db = ref.read(appDatabaseProvider);
    final digest = _digestDocuments(docs);
    final maxUpdated = await db.latestSyncDocumentUpdatedAtMs();
    final count = await db.latestSyncDocumentCount();
    _lastPushDigest = digest;
    _persistedPending = false;
    await _writeSetting(_kLastPushDigest, digest);
    await _writeSetting(_kLastPushMaxUpdatedAtMs, maxUpdated);
    await _writeSetting(_kLastPushCount, count);
    await _writeSetting(_kLastPushAtMs, nowMs);
    await _writeSetting(_kLastSyncedAtMs, nowMs);
    await _writeSetting(_kPendingSync, false);
    await _writeSetting(_kLastAutoSyncError, '');
    if (ref.mounted) {
      state = state.copyWith(
        pendingSync: false,
        lastSyncedAtMs: nowMs,
        clearLastAutoSyncError: true,
        error: clearVisibleError ? null : state.error,
      );
    }
  }

  /// True when the library currently differs from the last successfully pushed snapshot.
  Future<bool> _hasLocalChanges() async {
    final docs = await _collectCurrentDocuments();
    final pushedDigest = _lastPushDigest;
    if (pushedDigest == null) return docs.isNotEmpty;
    return _digestDocuments(docs) != pushedDigest;
  }

  /// Recomputes the pending flag from live/stored sync documents vs the last push snapshot.
  Future<bool> refreshPendingState() async {
    await _ensureMetaLoaded();
    try {
      final pending = await _hasLocalChanges() || _persistedPending;
      _persistedPending = pending;
      if (ref.mounted) {
        state = state.copyWith(pendingSync: pending, error: state.error);
      }
      await _writeSetting(_kPendingSync, pending);
      return pending;
    } catch (error) {
      debugPrint('OmniMusic: sync pending check skipped: ${error.runtimeType}');
      return state.pendingSync;
    }
  }

  /// Loads saved sync server credentials from secure storage into memory.
  Future<bool> loadSavedCredentials() async {
    try {
      final server = (await _secrets.read('sync.serverUrl') ?? '').trim();
      final user = (await _secrets.read('sync.username') ?? '').trim();
      final password = await _secrets.read('sync.password') ?? '';
      _savedServerUrl = server;
      _savedUsername = user;
      _savedPassword = password;
      return server.isNotEmpty && user.isNotEmpty && password.isNotEmpty;
    } catch (error) {
      debugPrint(
        'OmniMusic: sync credentials load skipped: ${error.runtimeType}',
      );
      return false;
    }
  }

  /// Whether secure storage holds a complete set of saved sync credentials.
  Future<bool> hasSavedCredentials() async {
    if ((_savedServerUrl ?? '').isEmpty ||
        (_savedUsername ?? '').isEmpty ||
        (_savedPassword ?? '').isEmpty) {
      await loadSavedCredentials();
    }
    return (_savedServerUrl ?? '').isNotEmpty &&
        (_savedUsername ?? '').isNotEmpty &&
        (_savedPassword ?? '').isNotEmpty;
  }

  /// Last loaded sync server URL (from secure storage).
  String? get savedServerUrl => _savedServerUrl;

  /// Last loaded sync username (from secure storage).
  String? get savedUsername => _savedUsername;

  /// Whether the periodic auto-sync timer is currently armed.
  bool get autoSyncTimerActive => _autoSyncTimer != null;

  /// Stops the periodic auto-sync timer (no-op when it is not running).
  void stopAutoSyncTimer() {
    _autoSyncGeneration++;
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
  }

  /// (Re)arms the periodic auto-sync timer from the persisted app settings.
  ///
  /// No timer is created unless auto-sync is enabled and credentials are saved.
  Future<void> startAutoSyncTimer() async {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
    final generation = ++_autoSyncGeneration;
    final settings = ref.read(appSettingsProvider);
    if (!settings.autoSyncEnabled) return;
    if (!await hasSavedCredentials()) return;
    if (!ref.mounted || generation != _autoSyncGeneration) return;
    final latest = ref.read(appSettingsProvider);
    if (!latest.autoSyncEnabled) return;
    final minutes = latest.autoSyncIntervalMinutes.clamp(
      kAutoSyncIntervalMinMinutes,
      kAutoSyncIntervalMaxMinutes,
    );
    _autoSyncTimer = Timer.periodic(Duration(minutes: minutes), (_) {
      unawaited(syncNow(silent: true));
    });
  }

  /// Called when the app returns to the foreground: retries pending sync when auto-sync is on.
  Future<void> onAppResumed() async {
    final settings = ref.read(appSettingsProvider);
    if (!settings.autoSyncEnabled) return;
    if (!await hasSavedCredentials()) return;
    await syncNow(silent: true);
  }

  /// Pulls the remote snapshot, merges it and pushes a fresh snapshot when local data
  /// changed or a previous push failed. Never throws; failures stay queued as pending.
  ///
  /// Concurrent callers share the in-flight run and receive its result. Silent runs (timer,
  /// app resume) never touch the busy flag, info or visible `error` banner.
  Future<bool> syncNow({bool silent = false}) {
    final existing = _inFlight;
    if (existing != null) return existing;
    late final Future<bool> run;
    run = _performSyncNow(silent: silent).whenComplete(() {
      if (identical(_inFlight, run)) _inFlight = null;
    });
    _inFlight = run;
    return run;
  }

  Future<bool> _performSyncNow({required bool silent}) async {
    await _ensureMetaLoaded();
    if (!silent && ref.mounted) {
      state = state.copyWith(
        busy: true,
        error: null,
        clearLastAutoSyncError: true,
      );
    }
    try {
      final hasCreds = await hasSavedCredentials();
      if (!hasCreds) {
        final pending = await _safeHasLocalChanges() || _persistedPending;
        _persistedPending = pending;
        await _writeSetting(_kPendingSync, pending);
        const message = 'Нет сохранённых учётных данных синхронизации';
        await _writeSetting(_kLastAutoSyncError, message);
        if (ref.mounted) {
          state = state.copyWith(
            busy: silent ? state.busy : false,
            pendingSync: pending,
            lastAutoSyncError: message,
            autoSyncStatus: 'Синхронизация не настроена',
            error: silent ? state.error : 'Синхронизация: $message',
          );
        }
        return false;
      }
      final serverUrl = _savedServerUrl!.trim();
      final username = _savedUsername!.trim();
      final password = _savedPassword!;
      final session = await _ensureSession(
        serverUrl,
        username,
        password,
        silent: silent,
      );
      if (!silent && ref.mounted) {
        // Keep the busy flag held for the whole manual sync (pull + push).
        state = state.copyWith(busy: true, error: state.error);
      }
      final (mode, proxyPort) = _route();
      final (tlsMode, tlsPin) = await _tlsSettings();
      final now = DateTime.now().millisecondsSinceEpoch;
      final remote = await _bridge.syncPullTls(
        session: session,
        tlsMode: tlsMode,
        tlsPinSha256: tlsPin,
        mode: mode,
        socksPort: proxyPort,
      );
      if (remote != null) {
        await _mergeRemote(username, password, remote);
        await _writeSetting(_kLastPullAtMs, now);
        if (ref.mounted) {
          state = state.copyWith(snapshot: remote, error: state.error);
        }
      }
      final localChanged = await _safeHasLocalChanges();
      final shouldPush = _persistedPending || localChanged;
      if (shouldPush) {
        final docs = await _collectAndPersistDocuments();
        final snapshot = _buildSnapshot(username, password, docs);
        await _bridge.syncPushTls(
          session: session,
          snapshot: snapshot,
          tlsMode: tlsMode,
          tlsPinSha256: tlsPin,
          mode: mode,
          socksPort: proxyPort,
        );
        await _recordPushSuccess(docs, now, clearVisibleError: !silent);
        if (ref.mounted) {
          state = state.copyWith(
            snapshot: snapshot,
            error: silent ? state.error : null,
          );
        }
      } else {
        _persistedPending = false;
        await _writeSetting(_kPendingSync, false);
        await _writeSetting(_kLastAutoSyncError, '');
        await _writeSetting(_kLastSyncedAtMs, now);
        if (ref.mounted) {
          state = state.copyWith(
            pendingSync: false,
            lastSyncedAtMs: now,
            clearLastAutoSyncError: true,
            error: silent ? state.error : null,
          );
        }
      }
      if (ref.mounted) {
        state = state.copyWith(
          busy: silent ? state.busy : false,
          pendingSync: false,
          lastSyncedAtMs: now,
          clearLastAutoSyncError: true,
          autoSyncStatus: shouldPush
              ? 'Синхронизировано · снимок отправлен'
              : 'Синхронизировано · изменений нет',
          info: silent ? state.info : 'Синхронизация завершена',
          error: silent ? state.error : null,
        );
      }
      return true;
    } catch (error) {
      final message = '$error';
      final lower = message.toLowerCase();
      final isAuthFailure =
          lower.contains('401') ||
          lower.contains('unauthorized') ||
          lower.contains('auth') ||
          lower.contains('credentials');
      final localChanged = await _safeHasLocalChanges();
      if (!isAuthFailure) {
        // Transient/network failure: keep the change queued for the next automatic retry.
        _persistedPending = true;
      }
      final pending = localChanged || _persistedPending;
      _persistedPending = pending;
      await _writeSetting(_kPendingSync, pending);
      await _writeSetting(_kLastAutoSyncError, message);
      if (ref.mounted) {
        state = state.copyWith(
          busy: silent ? state.busy : false,
          pendingSync: pending,
          lastAutoSyncError: message,
          autoSyncStatus: isAuthFailure
              ? 'Требуется вход в синхронизацию'
              : 'Ошибка синхронизации · повторим позже',
          error: silent ? state.error : 'Синхронизация: $message',
        );
      }
      return false;
    }
  }

  Future<bool> _safeHasLocalChanges() async {
    try {
      return await _hasLocalChanges();
    } catch (error) {
      debugPrint(
        'OmniMusic: sync local change check skipped: ${error.runtimeType}',
      );
      return false;
    }
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
    return (
      proxyPort == null ? rust.VpnMode.directOnly : rust.VpnMode.auto,
      proxyPort,
    );
  }

  String _deviceId() {
    return 'omnimusic-flutter';
  }

  Future<void> _rememberCreds(
    String serverUrl,
    String username,
    String password,
  ) async {
    _savedServerUrl = serverUrl.trim();
    _savedUsername = username.trim();
    _savedPassword = password;
    try {
      await _secrets.write('sync.serverUrl', serverUrl);
      await _secrets.write('sync.username', username);
      await _secrets.write('sync.password', password);
    } catch (_) {
      // Secure storage is best-effort on platforms without a keystore.
    }
  }

  Future<(String?, String?)> _tlsSettings() async {
    String? storedMode;
    String? storedPin;
    try {
      storedMode = await _secrets.read('sync.tlsMode');
      storedPin = await _secrets.read('sync.tlsPin');
    } catch (_) {
      // Secure storage is best-effort on platforms without a keystore.
    }
    final mode = (state.tlsMode ?? storedMode ?? '').trim();
    final pin = (state.tlsPin ?? storedPin ?? '').trim();
    return (
      mode.isEmpty || mode == 'system' ? null : mode,
      pin.isEmpty ? null : pin,
    );
  }

  /// Restores TLS mode/pin and the LAN server pairing from secure storage into state.
  Future<void> loadPersistedSecuritySettings() async {
    try {
      final mode = await _secrets.read('sync.tlsMode');
      final pin = await _secrets.read('sync.tlsPin');
      final lanPairing = await _secrets.read('lan.serverPairing');
      state = state.copyWith(
        tlsMode: (mode ?? '').trim(),
        tlsPin: (pin ?? '').trim(),
        lanPairing: (lanPairing ?? '').trim(),
      );
    } catch (_) {
      // Secure storage is best-effort on platforms without a keystore.
    }
  }

  /// Persists the TLS mode/pin used for HTTPS sync requests in secure storage.
  Future<void> setTlsSettings({String? mode, String? pin}) async {
    final normalizedMode = (mode ?? '').trim().isEmpty
        ? 'system'
        : mode!.trim();
    final normalizedPin = (pin ?? '').replaceAll(':', '').trim();
    state = state.copyWith(
      tlsMode: normalizedMode == 'system' ? '' : normalizedMode,
      tlsPin: normalizedPin,
    );
    try {
      await _secrets.write('sync.tlsMode', normalizedMode);
      if (normalizedPin.isEmpty) {
        await _secrets.delete('sync.tlsPin');
      } else {
        await _secrets.write('sync.tlsPin', normalizedPin);
      }
    } catch (_) {
      // Secure storage is best-effort on platforms without a keystore.
    }
  }

  /// Performs a TLS handshake against [serverUrl] using the configured mode/pin.
  Future<void> probeTls(String serverUrl) async {
    state = state.copyWith(busy: true, info: null);
    try {
      final (tlsMode, tlsPin) = await _tlsSettings();
      final (vpnMode, proxyPort) = _route();
      final raw = await _bridge.syncProbeTls(
        serverUrl: serverUrl.trim(),
        tlsMode: tlsMode,
        tlsPinSha256: tlsPin,
        mode: vpnMode,
        socksPort: proxyPort,
      );
      if (raw.trim() == 'none' || raw.trim().isEmpty) {
        state = state.copyWith(
          busy: false,
          tlsProbe: 'none',
          info: 'TLS: сервер работает по plain HTTP или режим system',
        );
        return;
      }
      final json = (jsonDecode(raw) as Map).cast<String, dynamic>();
      final fingerprint = (json['spki_sha256_hex'] ?? '').toString();
      final subject = (json['subject'] ?? '').toString();
      state = state.copyWith(
        busy: false,
        tlsProbe: raw,
        info:
            'TLS OK · SPKI SHA-256: ${fingerprint.isEmpty ? '—' : fingerprint}'
            '${subject.isEmpty ? '' : ' · $subject'}',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'TLS: $error');
    }
  }

  Future<bool> register(
    String serverUrl,
    String username,
    String password,
  ) async {
    state = state.copyWith(busy: true, info: null);
    final (vpnMode, proxyPort) = _route();
    final (tlsMode, tlsPin) = await _tlsSettings();
    try {
      await _bridge.syncRegisterTls(
        serverUrl: serverUrl.trim(),
        username: username.trim(),
        password: password,
        tlsMode: tlsMode,
        tlsPinSha256: tlsPin,
        mode: vpnMode,
        socksPort: proxyPort,
      );
      await _rememberCreds(serverUrl.trim(), username.trim(), password);
      state = state.copyWith(busy: false, info: 'Аккаунт синхронизации создан');
      unawaited(startAutoSyncTimer());
      return true;
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Регистрация: $error');
      return false;
    }
  }

  /// Signs in without touching the UI state in silent mode (used by background auto-sync).
  /// Public [login] keeps the visible busy/info/error behaviour.
  Future<rust.SyncSession> _ensureSession(
    String serverUrl,
    String username,
    String password, {
    required bool silent,
    bool forceLogin = false,
  }) async {
    final normalizedServer = serverUrl.trim();
    final normalizedUser = username.trim();
    final existing = state.session;
    if (!forceLogin &&
        existing != null &&
        existing.username == normalizedUser &&
        existing.serverUrl == normalizedServer) {
      return existing;
    }
    if (!silent && ref.mounted) {
      state = state.copyWith(busy: true, info: null, error: null);
    }
    final (vpnMode, proxyPort) = _route();
    final (tlsMode, tlsPin) = await _tlsSettings();
    try {
      final session = await _bridge.syncLoginTls(
        serverUrl: normalizedServer,
        username: normalizedUser,
        password: password,
        tlsMode: tlsMode,
        tlsPinSha256: tlsPin,
        mode: vpnMode,
        socksPort: proxyPort,
      );
      await _rememberCreds(normalizedServer, normalizedUser, password);
      if (ref.mounted) {
        state = state.copyWith(
          session: session,
          busy: silent ? state.busy : false,
          info: silent ? state.info : 'Вход выполнен: ${session.username}',
          error: state.error,
        );
      }
      unawaited(startAutoSyncTimer());
      return session;
    } catch (error) {
      if (!silent && ref.mounted) {
        state = state.copyWith(busy: false, error: state.error);
      }
      rethrow;
    }
  }

  Future<rust.SyncSession?> login(
    String serverUrl,
    String username,
    String password,
  ) async {
    if (ref.mounted) {
      state = state.copyWith(busy: true, info: null, error: null);
    }
    try {
      return await _ensureSession(
        serverUrl,
        username,
        password,
        silent: false,
        forceLogin: true,
      );
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(busy: false, error: 'Вход: $error');
      }
      return null;
    }
  }

  rust.EncryptedSnapshot _buildSnapshot(
    String username,
    String password,
    List<rust.SyncDocument> documents,
  ) {
    final keys = _bridge.syncDeriveKeys(username: username, password: password);
    return _bridge.syncEncryptSnapshot(
      keyHex: keys.encryptionKeyHex,
      documents: documents,
      deviceId: _deviceId(),
    );
  }

  /// Applies merged documents to the live library tables defensively: malformed payloads
  /// are skipped, newer local rows are preserved and missing foreign keys are ignored.
  Future<void> _applyMergedDocuments(List<rust.SyncDocument> merged) async {
    final db = ref.read(appDatabaseProvider);
    for (final doc in merged) {
      try {
        if (doc.collection == 'playlists') {
          if (doc.deleted) {
            await db.deleteSyncedPlaylist(doc.entityId);
            continue;
          }
          final decoded = jsonDecode(doc.payloadJson);
          if (decoded is! Map) continue;
          final map = decoded.cast<String, dynamic>();
          final name = map['name'];
          if (name is! String || name.trim().isEmpty) continue;
          List<({String trackId, int position, int addedAtMs})>? tracks;
          final rawTracks = map['tracks'];
          if (rawTracks is List) {
            tracks = <({String trackId, int position, int addedAtMs})>[];
            for (final entry in rawTracks) {
              if (entry is! Map) continue;
              final trackId = entry['track_id'];
              if (trackId is! String || trackId.trim().isEmpty) continue;
              final position = entry['position'];
              final addedAt = entry['added_at_ms'];
              tracks.add((
                trackId: trackId.trim(),
                position: position is num ? position.toInt() : tracks.length,
                addedAtMs: addedAt is num
                    ? addedAt.toInt()
                    : doc.updatedAtMs.toInt(),
              ));
            }
          }
          final description = map['description'];
          final smartRules = map['smart_rules_json'];
          final isSmart = map['is_smart'];
          await db.applySyncedPlaylist(
            id: doc.entityId,
            name: name.trim(),
            description: description is String ? description : null,
            isSmart: isSmart == true || isSmart == 1,
            smartRulesJson: smartRules is String ? smartRules : null,
            updatedAtMs: doc.updatedAtMs.toInt(),
            tracks: tracks,
          );
        } else if (doc.collection == 'favorites') {
          if (doc.deleted) {
            await db.deleteSyncedFavorite(doc.entityId);
            continue;
          }
          var createdAtMs = doc.updatedAtMs.toInt();
          final decoded = jsonDecode(doc.payloadJson);
          if (decoded is Map && decoded['created_at_ms'] is num) {
            createdAtMs = (decoded['created_at_ms'] as num).toInt();
          }
          await db.applySyncedFavorite(
            trackId: doc.entityId,
            createdAtMs: createdAtMs,
          );
        }
      } catch (error) {
        // Mutated/foreign payloads must never break sync or crash the app.
        debugPrint(
          'OmniMusic: sync document apply skipped: ${error.runtimeType}',
        );
      }
    }
  }

  Future<int> _mergeRemote(
    String username,
    String password,
    rust.EncryptedSnapshot snapshot,
  ) async {
    final keys = _bridge.syncDeriveKeys(username: username, password: password);
    final remote = _bridge.syncDecryptSnapshot(
      keyHex: keys.encryptionKeyHex,
      snapshot: snapshot,
    );
    final db = ref.read(appDatabaseProvider);
    final stored = await db.syncDocuments();
    final live = await db.collectLocalSyncDocuments();
    final local = _bridge.syncMergeDocuments(local: stored, remote: live);
    final merged = _bridge.syncMergeDocuments(local: local, remote: remote);
    for (final doc in merged) {
      await db.upsertSyncDocument(
        doc.collection,
        doc.entityId,
        doc.payloadJson,
        updatedAtMs: doc.updatedAtMs.toInt(),
        deleted: doc.deleted,
      );
    }
    await _applyMergedDocuments(merged);
    return merged.length;
  }

  Future<void> push(String serverUrl, String username, String password) async {
    state = state.copyWith(busy: true, info: null, error: null);
    try {
      var session = state.session;
      if (session == null ||
          session.username != username.trim() ||
          session.serverUrl != serverUrl.trim()) {
        session = await login(serverUrl, username, password);
        if (session == null) return;
      }
      final docs = await _collectAndPersistDocuments();
      final snapshot = _buildSnapshot(username.trim(), password, docs);
      final (mode, proxyPort) = _route();
      final (tlsMode, tlsPin) = await _tlsSettings();
      await _bridge.syncPushTls(
        session: session,
        snapshot: snapshot,
        tlsMode: tlsMode,
        tlsPinSha256: tlsPin,
        mode: mode,
        socksPort: proxyPort,
      );
      await _recordPushSuccess(docs, DateTime.now().millisecondsSinceEpoch);
      if (ref.mounted) {
        state = state.copyWith(
          snapshot: snapshot,
          busy: false,
          info: 'Снимок отправлен на сервер',
          error: null,
        );
      }
    } catch (error) {
      final message = '$error';
      _persistedPending = true;
      await _writeSetting(_kPendingSync, true);
      await _writeSetting(_kLastAutoSyncError, message);
      if (ref.mounted) {
        state = state.copyWith(
          busy: false,
          pendingSync: true,
          lastAutoSyncError: message,
          error: 'Отправка: $message',
        );
      }
    }
  }

  Future<void> pull(String serverUrl, String username, String password) async {
    state = state.copyWith(busy: true, info: null, error: null);
    try {
      var session = state.session;
      if (session == null ||
          session.username != username.trim() ||
          session.serverUrl != serverUrl.trim()) {
        session = await login(serverUrl, username, password);
        if (session == null) return;
      }
      final (mode, proxyPort) = _route();
      final (tlsMode, tlsPin) = await _tlsSettings();
      final snapshot = await _bridge.syncPullTls(
        session: session,
        tlsMode: tlsMode,
        tlsPinSha256: tlsPin,
        mode: mode,
        socksPort: proxyPort,
      );
      if (snapshot == null) {
        state = state.copyWith(busy: false, info: 'На сервере пока нет снимка');
        return;
      }
      final merged = await _mergeRemote(username.trim(), password, snapshot);
      final pending = await _safeHasLocalChanges() || _persistedPending;
      _persistedPending = pending;
      await _writeSetting(_kPendingSync, pending);
      if (ref.mounted) {
        state = state.copyWith(
          snapshot: snapshot,
          busy: false,
          pendingSync: pending,
          info: 'Получено документов после слияния: $merged',
          error: null,
        );
      }
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Получение: $error');
    }
  }

  Future<void> logout(
    String serverUrl,
    String username,
    String password,
  ) async {
    final session = state.session;
    if (session == null) return;
    final (mode, proxyPort) = _route();
    final (tlsMode, tlsPin) = await _tlsSettings();
    try {
      await _bridge.syncLogoutTls(
        session: session,
        tlsMode: tlsMode,
        tlsPinSha256: tlsPin,
        mode: mode,
        socksPort: proxyPort,
      );
      stopAutoSyncTimer();
      await _secrets.delete('sync.password');
      _savedPassword = '';
      state = state.copyWith(info: 'Сессия закрыта');
    } catch (error) {
      state = state.copyWith(error: 'Выход: $error');
    }
  }

  Future<void> webdavPut(
    String url,
    String username,
    String password,
    String syncUser,
    String syncPassword,
  ) async {
    state = state.copyWith(busy: true, info: null, error: null);
    try {
      final docs = await _collectAndPersistDocuments();
      final snapshot = _buildSnapshot(syncUser, syncPassword, docs);
      final (mode, proxyPort) = _route();
      await _bridge.syncWebdavPut(
        url: url.trim(),
        username: username,
        password: password,
        snapshot: snapshot,
        mode: mode,
        socksPort: proxyPort,
      );
      await _recordPushSuccess(docs, DateTime.now().millisecondsSinceEpoch);
      if (ref.mounted) {
        state = state.copyWith(
          snapshot: snapshot,
          busy: false,
          info: 'WebDAV: снимок загружен',
          error: null,
        );
      }
    } catch (error) {
      final message = '$error';
      _persistedPending = true;
      await _writeSetting(_kPendingSync, true);
      await _writeSetting(_kLastAutoSyncError, message);
      if (ref.mounted) {
        state = state.copyWith(
          busy: false,
          pendingSync: true,
          lastAutoSyncError: message,
          error: 'WebDAV PUT: $message',
        );
      }
    }
  }

  Future<void> webdavGet(
    String url,
    String username,
    String password,
    String syncUser,
    String syncPassword,
  ) async {
    state = state.copyWith(busy: true, info: null, error: null);
    try {
      final (mode, proxyPort) = _route();
      final snapshot = await _bridge.syncWebdavGet(
        url: url.trim(),
        username: username,
        password: password,
        mode: mode,
        socksPort: proxyPort,
      );
      final merged = await _mergeRemote(syncUser, syncPassword, snapshot);
      final pending = await _safeHasLocalChanges() || _persistedPending;
      _persistedPending = pending;
      await _writeSetting(_kPendingSync, pending);
      if (ref.mounted) {
        state = state.copyWith(
          snapshot: snapshot,
          busy: false,
          pendingSync: pending,
          info: 'WebDAV: слияние, документов: $merged',
          error: null,
        );
      }
    } catch (error) {
      state = state.copyWith(busy: false, error: 'WebDAV GET: $error');
    }
  }

  Future<void> githubPut(
    String token,
    String repo,
    String path,
    String message,
    String? sha,
    String syncUser,
    String syncPassword,
  ) async {
    state = state.copyWith(busy: true, info: null, error: null);
    try {
      final docs = await _collectAndPersistDocuments();
      final snapshot = _buildSnapshot(syncUser, syncPassword, docs);
      final (mode, proxyPort) = _route();
      await _bridge.syncGithubPut(
        token: token.trim(),
        repo: repo.trim(),
        path: path.trim(),
        snapshot: snapshot,
        sha: sha?.trim().isEmpty == true ? null : sha?.trim(),
        message: message.trim().isEmpty
            ? 'OmniMusic sync snapshot'
            : message.trim(),
        mode: mode,
        socksPort: proxyPort,
      );
      await _recordPushSuccess(docs, DateTime.now().millisecondsSinceEpoch);
      if (ref.mounted) {
        state = state.copyWith(
          snapshot: snapshot,
          busy: false,
          info: 'GitHub: снимок загружен',
          error: null,
        );
      }
    } catch (error) {
      final message = '$error';
      _persistedPending = true;
      await _writeSetting(_kPendingSync, true);
      await _writeSetting(_kLastAutoSyncError, message);
      if (ref.mounted) {
        state = state.copyWith(
          busy: false,
          pendingSync: true,
          lastAutoSyncError: message,
          error: 'GitHub PUT: $message',
        );
      }
    }
  }

  Future<void> githubGet(
    String token,
    String repo,
    String path,
    String syncUser,
    String syncPassword,
  ) async {
    state = state.copyWith(busy: true, info: null, error: null);
    try {
      final (mode, proxyPort) = _route();
      final snapshot = await _bridge.syncGithubGet(
        token: token.trim(),
        repo: repo.trim(),
        path: path.trim(),
        mode: mode,
        socksPort: proxyPort,
      );
      final merged = await _mergeRemote(syncUser, syncPassword, snapshot);
      final pending = await _safeHasLocalChanges() || _persistedPending;
      _persistedPending = pending;
      await _writeSetting(_kPendingSync, pending);
      if (ref.mounted) {
        state = state.copyWith(
          snapshot: snapshot,
          busy: false,
          pendingSync: pending,
          info: 'GitHub: слияние, документов: $merged',
          error: null,
        );
      }
    } catch (error) {
      state = state.copyWith(busy: false, error: 'GitHub GET: $error');
    }
  }

  void encryptBackup(String password, String plaintext) {
    try {
      final envelope = _bridge.backupEncrypt(
        password: password,
        plaintext: plaintext,
      );
      state = state.copyWith(
        backupEnvelope: envelope,
        info: 'Резервная копия зашифрована (Argon2id + AES-GCM)',
      );
    } catch (error) {
      state = state.copyWith(error: 'Шифрование: $error');
    }
  }

  void decryptBackup(String password, String envelope) {
    try {
      final plain = _bridge.backupDecrypt(
        password: password,
        envelopeJson: envelope,
      );
      state = state.copyWith(
        backupPlain: plain,
        error: null,
        info: 'Резервная копия расшифрована',
      );
    } catch (error) {
      state = state.copyWith(error: 'Расшифровка: $error');
    }
  }

  Timer? _jamTimer;
  String? _jamPeer;

  rust.CanonicalTrack _canonicalFromQueueItem(PlayerQueueItem item) {
    final existing = item.track;
    if (existing != null) return existing;
    return rust.CanonicalTrack(
      id: item.id,
      title: item.title,
      artists: item.artists,
      album: item.album,
      durationMs: BigInt.from(item.duration?.inMilliseconds ?? 0),
      isExplicit: false,
      hasCleanVersion: false,
      localPath: item.localPath,
      cacheStatus: rust.CacheStatus.downloaded,
      bitrateKbps: item.bitrateKbps,
      container: null,
      codec: null,
      addedAtMs: DateTime.now().millisecondsSinceEpoch,
      sourceHints: {
        if (item.youtubeId != null) 'youtube': item.youtubeId!,
        if (item.kind == PlaybackKind.radio)
          'radio': item.id.startsWith('radio:')
              ? item.id.substring(6)
              : item.id,
      },
    );
  }

  rust.LanPlaybackState _buildLanState({
    required String hostName,
    required bool jamMode,
  }) {
    final player = ref.read(playerControllerProvider);
    final current = player.current;
    return rust.LanPlaybackState(
      trackId: current?.id,
      track: current == null ? null : _canonicalFromQueueItem(current),
      positionMs: BigInt.from(player.audio.position.inMilliseconds),
      isPlaying: player.audio.playing,
      volume: player.volume,
      queue: [
        for (final item in player.queue.take(200))
          _canonicalFromQueueItem(item),
      ],
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      hostName: hostName.trim().isEmpty ? 'OmniMusic' : hostName.trim(),
      jamMode: jamMode,
    );
  }

  /// Starts the LAN server with HMAC pairing auth (and optional TLS). A fresh pairing
  /// payload (peerId, 32-byte lanToken, certificate fingerprint) is generated and persisted
  /// in secure storage when none is supplied; share it via the pairing QR.
  Future<void> lanStart(
    int port,
    String hostName, {
    bool jamMode = false,
    bool useTls = false,
    bool bindLan = true,
  }) async {
    state = state.copyWith(busy: true, info: null);
    try {
      _jamTimer?.cancel();
      _jamTimer = null;
      _jamPeer = null;
      final initial = _buildLanState(hostName: hostName, jamMode: jamMode);
      var pairing = (state.lanPairing ?? '').trim();
      if (pairing.isEmpty) {
        try {
          pairing = (await _secrets.read('lan.serverPairing'))?.trim() ?? '';
        } catch (_) {
          pairing = '';
        }
      }
      if (pairing.isEmpty) {
        pairing = _bridge.lanPairingGenerate().trim();
      }
      final raw = await _bridge.lanServerStartAuth(
        port: port,
        initial: initial,
        pairingJson: pairing.isEmpty ? null : pairing,
        bindLan: bindLan,
        useTls: useTls,
      );
      var addr = raw.trim();
      var effectivePairing = pairing;
      if (raw.trimLeft().startsWith('{')) {
        final map = (jsonDecode(raw) as Map).cast<String, dynamic>();
        addr = (map['addr'] ?? '').toString().trim();
        final returned = (map['pairing'] ?? '').toString().trim();
        if (returned.isNotEmpty) effectivePairing = returned;
      }
      var advertise = addr;
      try {
        final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4,
          includeLoopback: false,
        );
        String? localIp;
        for (final iface in interfaces) {
          for (final address in iface.addresses) {
            if (!address.isLoopback) {
              localIp = address.address;
              break;
            }
          }
          if (localIp != null) break;
        }
        if (localIp != null) {
          advertise = '$localIp:$port';
        }
      } catch (_) {
        // Fall back to the bound address if network interfaces are unavailable.
      }
      if (effectivePairing.isNotEmpty) {
        try {
          await _secrets.write('lan.serverPairing', effectivePairing);
        } catch (_) {
          // Secure storage is best-effort on platforms without a keystore.
        }
      }
      state = state.copyWith(
        lanState: initial,
        lanAddress: advertise,
        lanPairing: effectivePairing,
        lanTls: useTls,
        lanRunning: true,
        jamActive: jamMode,
        busy: false,
        info:
            'LAN-сервер запущен: $advertise'
            '${useTls ? ' · TLS' : ''}${effectivePairing.isEmpty ? '' : ' · пейринг включён'}',
      );
      if (jamMode) {
        _startJamTimer();
      }
    } catch (error) {
      state = state.copyWith(busy: false, error: 'LAN сервер: $error');
    }
  }

  /// Validates and stores the pairing payload of a remote LAN host we want to control.
  bool setPeerPairing(String pairingJson) {
    final trimmed = pairingJson.trim();
    if (trimmed.isEmpty) return false;
    try {
      final normalized = _bridge.lanPairingParse(pairingJson: trimmed);
      state = state.copyWith(
        peerPairing: normalized,
        info: 'Пейринг LAN принят',
      );
      return true;
    } catch (error) {
      state = state.copyWith(error: 'Пейринг LAN: $error');
      return false;
    }
  }

  Future<String?> _pairingForPeer(String addr) async {
    final trimmed = addr.trim();
    if (state.peerPairing != null &&
        state.peerPairing!.isNotEmpty &&
        state.lanAddress != null &&
        _normalizedPeer(state.lanAddress!) == trimmed) {
      return state.peerPairing;
    }
    try {
      final stored = await _secrets.read('lan.peerPairings');
      if (stored == null || stored.trim().isEmpty) return state.peerPairing;
      final map = jsonDecode(stored);
      if (map is Map && map[trimmed] is String) {
        return (map[trimmed] as String).trim();
      }
    } catch (_) {
      // Corrupt or unavailable pairing cache: fall back to the in-memory pairing.
    }
    return state.peerPairing;
  }

  Future<void> _rememberPeerPairing(String addr, String? pairing) async {
    final trimmed = addr.trim();
    if (trimmed.isEmpty || pairing == null || pairing.trim().isEmpty) return;
    try {
      final stored = await _secrets.read('lan.peerPairings');
      final map = <String, dynamic>{};
      if (stored != null && stored.trim().isNotEmpty) {
        final decoded = jsonDecode(stored);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            map[entry.key.toString()] = entry.value.toString();
          }
        }
      }
      map[trimmed] = pairing.trim();
      await _secrets.write('lan.peerPairings', jsonEncode(map));
    } catch (_) {
      // Secure storage is best-effort on platforms without a keystore.
    }
  }

  static String _normalizedPeer(String address) {
    final trimmed = address.trim();
    return trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
  }

  String? _certFingerprintOf(String? pairingJson) {
    if (pairingJson == null || pairingJson.trim().isEmpty) return null;
    try {
      final map = jsonDecode(pairingJson);
      if (map is Map) {
        final value = (map['certFingerprint'] ?? '').toString().trim();
        if (value.isEmpty) return null;
        return value.replaceAll(':', '').replaceAll(' ', '').toLowerCase();
      }
    } catch (_) {
      // Malformed pairing JSON is rejected by the bridge parser; no fingerprint to compare.
    }
    return null;
  }

  /// Returns an error message when the stored fingerprint of [addr] no longer matches the
  /// pairing used to talk to it (device replaced or revoked).
  Future<String?> _fingerprintMismatch(String addr, String? pairingJson) async {
    final incoming = _certFingerprintOf(pairingJson);
    if (incoming == null) return null;
    try {
      final stored = await ref
          .read(appDatabaseProvider)
          .syncPeerByAddress(addr.trim());
      final known = (stored?['fingerprint'] ?? '').toString().trim();
      if (known.isEmpty) return null;
      final normalized = known
          .replaceAll(':', '')
          .replaceAll(' ', '')
          .toLowerCase();
      if (normalized != incoming) {
        return 'отпечаток устройства изменился (${normalized.substring(0, normalized.length.clamp(0, 8))}… != ${incoming.substring(0, incoming.length.clamp(0, 8))}…) — устройство заменено или отозвано';
      }
    } catch (error) {
      debugPrint('OmniMusic: sync peer fingerprint check skipped: $error');
    }
    return null;
  }

  void _startJamTimer() {
    _jamTimer?.cancel();
    _jamTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!ref.mounted) {
        _jamTimer?.cancel();
        _jamTimer = null;
        return;
      }
      try {
        final current = state.lanState;
        if (current == null) return;
        final next = _buildLanState(hostName: current.hostName, jamMode: true);
        _bridge.lanServerSetState(state: next);
        state = state.copyWith(lanState: next);
        final peer = _jamPeer;
        if (peer != null && peer.isNotEmpty) {
          await _bridge.lanClientSetStateAuth(
            addr: peer,
            state: next,
            pairingJson: await _pairingForPeer(peer),
          );
        }
      } catch (_) {
        // Jam sync is best-effort; the next tick retries.
      }
    });
  }

  void lanStop() {
    _jamTimer?.cancel();
    _jamTimer = null;
    _jamPeer = null;
    try {
      final stopped = _bridge.lanServerStop();
      state = state.copyWith(
        jamActive: false,
        lanRunning: false,
        info: stopped ? 'LAN-сервер остановлен' : 'LAN-сервер не был запущен',
      );
    } catch (error) {
      state = state.copyWith(error: 'LAN стоп: $error');
    }
  }

  /// Discovers OmniMusic peers on the local network via the UDP discovery responder.
  Future<void> discoverLan({int timeoutMs = 1500, int port = 8765}) async {
    state = state.copyWith(busy: true, info: null);
    try {
      final hosts = await _bridge.lanDiscoverHosts(
        timeoutMs: timeoutMs,
        port: port,
      );
      final peers = [for (final host in hosts) '${host.trim()}:$port'];
      state = state.copyWith(
        discoveredPeers: peers,
        busy: false,
        info: peers.isEmpty
            ? 'LAN: устройства не найдены'
            : 'LAN: найдено устройств: ${peers.length}',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'LAN discovery: $error');
    }
  }

  /// Push-and-play handoff to a LAN peer (optional Jam mode). The peer receives the queue,
  /// current track, position and volume via the LAN protocol.
  Future<void> handoffTo(String addr, {bool jam = false}) async {
    state = state.copyWith(busy: true, info: null);
    try {
      final current = state.lanState;
      final next = _buildLanState(
        hostName: current?.hostName ?? 'OmniMusic',
        jamMode: jam,
      );
      final pairing = await _pairingForPeer(addr);
      final mismatch = await _fingerprintMismatch(addr, pairing);
      if (mismatch != null) {
        state = state.copyWith(busy: false, error: 'Handoff: $mismatch');
        return;
      }
      final accepted = await _bridge.lanClientSetStateAuth(
        addr: addr.trim(),
        state: next,
        pairingJson: pairing,
      );
      await _rememberPeerPairing(addr, pairing);
      try {
        await ref
            .read(appDatabaseProvider)
            .addSyncPeer(
              accepted.hostName,
              address: addr.trim(),
              fingerprint: _certFingerprintOf(pairing),
            );
      } catch (error) {
        // Peer history is best-effort; the handoff itself already succeeded.
        debugPrint('OmniMusic: sync peer remember skipped: $error');
      }
      _jamPeer = jam ? addr.trim() : null;
      if (jam) {
        _startJamTimer();
      } else {
        _jamTimer?.cancel();
        _jamTimer = null;
      }
      state = state.copyWith(
        lanState: accepted,
        jamActive: jam,
        busy: false,
        info: jam
            ? 'Jam: синхронизация с ${addr.trim()}'
            : 'Handoff отправлен на ${addr.trim()}',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Handoff: $error');
    }
  }

  /// Applies the peer's LAN playback state locally (Handoff/Connect pull) and starts playback.
  Future<void> applyRemoteLan(String addr) async {
    state = state.copyWith(busy: true, info: null);
    try {
      final pairing = await _pairingForPeer(addr);
      final mismatch = await _fingerprintMismatch(addr, pairing);
      if (mismatch != null) {
        state = state.copyWith(busy: false, error: 'LAN apply: $mismatch');
        return;
      }
      final remote = await _bridge.lanClientGetStateAuth(
        addr: addr.trim(),
        pairingJson: pairing,
      );
      final db = ref.read(appDatabaseProvider);
      final stations = await db.savedRadioStations();
      Future<PlayerQueueItem> toQueueItem(rust.CanonicalTrack track) async {
        final stationId = track.sourceHints['radio'];
        if (stationId != null) {
          for (final station in stations) {
            if (station.id == stationId) {
              return PlayerQueueItem.fromRadio(
                id: station.id,
                name: station.name,
                streamUrl: station.streamUrl,
                countryCode: station.countryCode,
                codec: station.codec,
                bitrateKbps: station.bitrateKbps,
              );
            }
          }
        }
        return track.localPath != null && track.localPath!.isNotEmpty
            ? PlayerQueueItem.fromLocalTrack(track, context: 'lan')
            : PlayerQueueItem.fromCatalogTrack(track, context: 'lan');
      }

      final tracks = <PlayerQueueItem>[];
      if (remote.queue.isNotEmpty) {
        for (final track in remote.queue) {
          tracks.add(await toQueueItem(track));
        }
      } else if (remote.track != null) {
        tracks.add(await toQueueItem(remote.track!));
      }
      final player = ref.read(playerControllerProvider.notifier);
      if (tracks.isNotEmpty) {
        var startIndex = tracks.indexWhere((t) => t.id == remote.trackId);
        if (startIndex < 0) startIndex = 0;
        await player.playQueue(tracks, startIndex: startIndex);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        await player.seek(Duration(milliseconds: remote.positionMs.toInt()));
      }
      await player.setVolume(remote.volume);
      if (!remote.isPlaying) {
        await player.togglePlayPause();
      }
      state = state.copyWith(
        lanState: remote,
        jamActive: remote.jamMode,
        busy: false,
        info: 'Принято состояние от ${remote.hostName}',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'LAN apply: $error');
    }
  }

  void lanSetState(
    String addr, {
    required bool isPlaying,
    int positionMs = 0,
    bool? jamMode,
  }) {
    try {
      final next = rust.LanPlaybackState(
        trackId: state.lanState?.trackId,
        track: state.lanState?.track,
        positionMs: BigInt.from(positionMs),
        isPlaying: isPlaying,
        volume: state.lanState?.volume ?? 1.0,
        queue: state.lanState?.queue ?? const [],
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        hostName: state.lanState?.hostName ?? 'OmniMusic',
        jamMode: jamMode ?? state.lanState?.jamMode ?? state.jamActive,
      );
      _bridge.lanServerSetState(state: next);
      state = state.copyWith(lanState: next, info: 'LAN состояние обновлено');
    } catch (error) {
      state = state.copyWith(error: 'LAN состояние: $error');
    }
  }

  Future<void> setPeer(String address, {String? pairingJson}) async {
    final trimmed = address.trim();
    if (trimmed.isEmpty) return;
    String? pairing = state.peerPairing;
    final rawPairing = pairingJson?.trim() ?? '';
    if (rawPairing.isNotEmpty) {
      try {
        pairing = _bridge.lanPairingParse(pairingJson: rawPairing);
      } catch (_) {
        // Keep the previous pairing when the scanned payload is malformed.
      }
    }
    state = state.copyWith(
      lanAddress: trimmed,
      peerPairing: pairing,
      info: 'LAN-адрес из QR: $trimmed',
    );
    await _rememberPeerPairing(trimmed, pairing);
  }

  /// Revokes a paired device: removes its stored pairing, forgets its fingerprint and stops
  /// trusting the old address. Future Handoff/Jam attempts require a fresh pairing QR.
  Future<void> revokePeer(String address) async {
    final addr = address.trim();
    if (addr.isEmpty) return;
    try {
      await ref.read(appDatabaseProvider).deleteSyncPeerByAddress(addr);
    } catch (error) {
      debugPrint('OmniMusic: sync peer delete skipped: $error');
    }
    try {
      final stored = await _secrets.read('lan.peerPairings');
      if (stored != null && stored.trim().isNotEmpty) {
        final decoded = jsonDecode(stored);
        if (decoded is Map) {
          final map = <String, dynamic>{
            for (final entry in decoded.entries)
              entry.key.toString(): entry.value.toString(),
          };
          map.remove(addr);
          await _secrets.write('lan.peerPairings', jsonEncode(map));
        }
      }
    } catch (_) {
      // Secure storage is best-effort on platforms without a keystore.
    }
    if (_normalizedPeer(state.lanAddress ?? '') == addr) {
      _jamTimer?.cancel();
      _jamTimer = null;
      _jamPeer = null;
      state = state.copyWith(
        clearPeerPairing: true,
        clearLanAddress: true,
        jamActive: false,
        info: 'Устройство $addr отозвано',
      );
    } else {
      state = state.copyWith(info: 'Устройство $addr отозвано');
    }
  }

  /// Replaces the LAN server pairing with a fresh one (rotates the HMAC token + TLS
  /// fingerprint) so previously shared pairing codes stop working. When the server was
  /// running it is restarted with the new pairing.
  Future<void> rotateServerPairing({
    required int port,
    required String hostName,
    bool useTls = false,
  }) async {
    final wasRunning = state.lanRunning;
    final jamMode = state.jamActive;
    try {
      await _secrets.delete('lan.serverPairing');
    } catch (_) {
      // Secure storage is best-effort on platforms without a keystore.
    }
    state = state.copyWith(lanPairing: '', clearPeerPairing: true);
    try {
      _bridge.lanServerStop();
    } catch (error) {
      debugPrint('OmniMusic: LAN server stop during rotation skipped: $error');
    }
    if (wasRunning) {
      await lanStart(port, hostName, jamMode: jamMode, useTls: useTls);
      if (state.error == null) {
        state = state.copyWith(info: 'Пейринг LAN обновлён');
      }
      return;
    }
    final fresh = _bridge.lanPairingGenerate().trim();
    if (fresh.isEmpty) {
      state = state.copyWith(error: 'Пейринг LAN: ядро не вернуло пейринг');
      return;
    }
    try {
      await _secrets.write('lan.serverPairing', fresh);
    } catch (_) {
      // Secure storage is best-effort on platforms without a keystore.
    }
    state = state.copyWith(
      lanPairing: fresh,
      lanRunning: false,
      jamActive: false,
      info: 'Пейринг LAN обновлён',
    );
  }

  Future<void> lanGet(String addr) async {
    state = state.copyWith(busy: true, info: null);
    try {
      final remote = await _bridge.lanClientGetStateAuth(
        addr: addr.trim(),
        pairingJson: await _pairingForPeer(addr),
      );
      state = state.copyWith(
        lanState: remote,
        busy: false,
        info: 'Получено состояние от ${remote.hostName}',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'LAN GET: $error');
    }
  }

  Future<void> lanPing(String addr) async {
    try {
      final clock = await _bridge.lanClientPingAuth(
        addr: addr.trim(),
        pairingJson: await _pairingForPeer(addr),
      );
      state = state.copyWith(
        clock: clock,
        info: 'RTT: ${clock.rttMs} мс · offset: ${clock.offsetMs} мс',
      );
    } catch (error) {
      state = state.copyWith(error: 'LAN ping: $error');
    }
  }
}

final syncControllerProvider = NotifierProvider<SyncController, SyncState>(
  SyncController.new,
);
