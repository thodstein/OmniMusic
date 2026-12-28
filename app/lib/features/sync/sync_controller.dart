import 'package:flutter_riverpod/flutter_riverpod.dart';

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
    this.backupEnvelope = '',
    this.backupPlain = '',
    this.busy = false,
    this.error,
    this.info,
  });

  final rust.SyncSession? session;
  final rust.EncryptedSnapshot? snapshot;
  final rust.LanPlaybackState? lanState;
  final rust.ClockSync? clock;
  final String backupEnvelope;
  final String backupPlain;
  final bool busy;
  final String? error;
  final String? info;

  SyncState copyWith({
    rust.SyncSession? session,
    rust.EncryptedSnapshot? snapshot,
    rust.LanPlaybackState? lanState,
    rust.ClockSync? clock,
    String? backupEnvelope,
    String? backupPlain,
    bool? busy,
    String? error,
    String? info,
  }) => SyncState(
    session: session ?? this.session,
    snapshot: snapshot ?? this.snapshot,
    lanState: lanState ?? this.lanState,
    clock: clock ?? this.clock,
    backupEnvelope: backupEnvelope ?? this.backupEnvelope,
    backupPlain: backupPlain ?? this.backupPlain,
    busy: busy ?? this.busy,
    error: error,
    info: info ?? this.info,
  );
}

class SyncController extends Notifier<SyncState> {
  late CoreBridge _bridge;
  late SecretStore _secrets;

  @override
  SyncState build() {
    _bridge = ref.watch(coreBridgeProvider);
    _secrets = ref.watch(secretStoreProvider);
    return const SyncState();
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
    try {
      await _secrets.write('sync.serverUrl', serverUrl);
      await _secrets.write('sync.username', username);
      await _secrets.write('sync.password', password);
    } catch (_) {
      // Secure storage is best-effort on platforms without a keystore.
    }
  }

  Future<bool> register(
    String serverUrl,
    String username,
    String password,
  ) async {
    state = state.copyWith(busy: true, info: null);
    final (mode, proxyPort) = _route();
    try {
      await _bridge.syncRegister(
        serverUrl: serverUrl.trim(),
        username: username.trim(),
        password: password,
        mode: mode,
        socksPort: proxyPort,
      );
      await _rememberCreds(serverUrl.trim(), username.trim(), password);
      state = state.copyWith(busy: false, info: 'Аккаунт синхронизации создан');
      return true;
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Регистрация: $error');
      return false;
    }
  }

  Future<rust.SyncSession?> login(
    String serverUrl,
    String username,
    String password,
  ) async {
    state = state.copyWith(busy: true, info: null);
    final (mode, proxyPort) = _route();
    try {
      final session = await _bridge.syncLogin(
        serverUrl: serverUrl.trim(),
        username: username.trim(),
        password: password,
        mode: mode,
        socksPort: proxyPort,
      );
      await _rememberCreds(serverUrl.trim(), username.trim(), password);
      state = state.copyWith(
        session: session,
        busy: false,
        info: 'Вход выполнен: ${session.username}',
      );
      return session;
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Вход: $error');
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
    final local = await db.syncDocuments();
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
    return merged.length;
  }

  Future<void> push(String serverUrl, String username, String password) async {
    state = state.copyWith(busy: true, info: null);
    try {
      var session = state.session;
      if (session == null ||
          session.username != username.trim() ||
          session.serverUrl != serverUrl.trim()) {
        session = await login(serverUrl, username, password);
        if (session == null) return;
      }
      final db = ref.read(appDatabaseProvider);
      final snapshot = _buildSnapshot(
        username.trim(),
        password,
        await db.syncDocuments(),
      );
      final (mode, proxyPort) = _route();
      await _bridge.syncPush(
        session: session,
        snapshot: snapshot,
        mode: mode,
        socksPort: proxyPort,
      );
      state = state.copyWith(
        snapshot: snapshot,
        busy: false,
        info: 'Снимок отправлен на сервер',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Отправка: $error');
    }
  }

  Future<void> pull(String serverUrl, String username, String password) async {
    state = state.copyWith(busy: true, info: null);
    try {
      var session = state.session;
      if (session == null ||
          session.username != username.trim() ||
          session.serverUrl != serverUrl.trim()) {
        session = await login(serverUrl, username, password);
        if (session == null) return;
      }
      final (mode, proxyPort) = _route();
      final snapshot = await _bridge.syncPull(
        session: session,
        mode: mode,
        socksPort: proxyPort,
      );
      if (snapshot == null) {
        state = state.copyWith(busy: false, info: 'На сервере пока нет снимка');
        return;
      }
      final merged = await _mergeRemote(username.trim(), password, snapshot);
      state = state.copyWith(
        snapshot: snapshot,
        busy: false,
        info: 'Получено документов после слияния: $merged',
      );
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
    try {
      await _bridge.syncLogout(
        session: session,
        mode: mode,
        socksPort: proxyPort,
      );
      await _secrets.delete('sync.password');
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
    state = state.copyWith(busy: true, info: null);
    try {
      final db = ref.read(appDatabaseProvider);
      final snapshot = _buildSnapshot(
        syncUser,
        syncPassword,
        await db.syncDocuments(),
      );
      final (mode, proxyPort) = _route();
      await _bridge.syncWebdavPut(
        url: url.trim(),
        username: username,
        password: password,
        snapshot: snapshot,
        mode: mode,
        socksPort: proxyPort,
      );
      state = state.copyWith(
        snapshot: snapshot,
        busy: false,
        info: 'WebDAV: снимок загружен',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'WebDAV PUT: $error');
    }
  }

  Future<void> webdavGet(
    String url,
    String username,
    String password,
    String syncUser,
    String syncPassword,
  ) async {
    state = state.copyWith(busy: true, info: null);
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
      state = state.copyWith(
        snapshot: snapshot,
        busy: false,
        info: 'WebDAV: слияние, документов: $merged',
      );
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
    state = state.copyWith(busy: true, info: null);
    try {
      final db = ref.read(appDatabaseProvider);
      final snapshot = _buildSnapshot(
        syncUser,
        syncPassword,
        await db.syncDocuments(),
      );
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
      state = state.copyWith(
        snapshot: snapshot,
        busy: false,
        info: 'GitHub: снимок загружен',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'GitHub PUT: $error');
    }
  }

  Future<void> githubGet(
    String token,
    String repo,
    String path,
    String syncUser,
    String syncPassword,
  ) async {
    state = state.copyWith(busy: true, info: null);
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
      state = state.copyWith(
        snapshot: snapshot,
        busy: false,
        info: 'GitHub: слияние, документов: $merged',
      );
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

  Future<void> lanStart(int port, String hostName) async {
    state = state.copyWith(busy: true, info: null);
    try {
      final player = ref.read(playerControllerProvider);
      final current = player.current;
      final initial = rust.LanPlaybackState(
        trackId: current?.id,
        track: current?.track,
        positionMs: BigInt.from(player.audio.position.inMilliseconds),
        isPlaying: player.audio.playing,
        volume: player.volume,
        queue: const [],
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        hostName: hostName.trim().isEmpty ? 'OmniMusic' : hostName.trim(),
        jamMode: false,
      );
      final addr = await _bridge.lanServerStart(port: port, initial: initial);
      state = state.copyWith(
        lanState: initial,
        busy: false,
        info: 'LAN-сервер запущен: $addr',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'LAN сервер: $error');
    }
  }

  void lanStop() {
    try {
      final stopped = _bridge.lanServerStop();
      state = state.copyWith(
        info: stopped ? 'LAN-сервер остановлен' : 'LAN-сервер не был запущен',
      );
    } catch (error) {
      state = state.copyWith(error: 'LAN стоп: $error');
    }
  }

  void lanSetState(String addr, {required bool isPlaying, int positionMs = 0}) {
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
        jamMode: false,
      );
      _bridge.lanServerSetState(state: next);
      state = state.copyWith(lanState: next, info: 'LAN состояние обновлено');
    } catch (error) {
      state = state.copyWith(error: 'LAN состояние: $error');
    }
  }

  Future<void> lanGet(String addr) async {
    state = state.copyWith(busy: true, info: null);
    try {
      final remote = await _bridge.lanClientGetState(addr: addr.trim());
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
      final clock = await _bridge.lanClientPing(addr: addr.trim());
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
