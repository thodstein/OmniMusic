import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/theme.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/playlists/playlists_controller.dart';
import 'package:omnimusic/features/playlists/playlists_page.dart';
import 'package:omnimusic/features/playlists/smart_rules.dart';
import 'package:omnimusic/features/sync/sync_controller.dart';
import 'package:omnimusic/features/sync/sync_page.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';
import 'support/harness.dart';

String _readMigration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

Future<(AppDatabase, Directory)> _openDb() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-auto-sync-');
  final migrations = parseMigrations({
    '0001_initial.sql': _readMigration('0001_initial.sql'),
    '0002_sprints_2_7.sql': _readMigration('0002_sprints_2_7.sql'),
    '0003_sprint_extensions.sql': _readMigration('0003_sprint_extensions.sql'),
    '0004_0_2_trackers_podcasts.sql': _readMigration(
      '0004_0_2_trackers_podcasts.sql',
    ),
    '0005_0_3_podcast_state.sql': _readMigration('0005_0_3_podcast_state.sql'),
  });
  final (db, report) = await AppDatabase.open(
    p.join(dir.path, 'omnimusic.sqlite'),
    migrations,
    backupDir: p.join(dir.path, 'backups'),
  );
  expect(report.toVersion, 5);
  return (db, dir);
}

class _SyncBridge extends FakeCoreBridge {
  int loginCalls = 0;
  int pullCalls = 0;
  int pushCalls = 0;
  bool failLogin = false;
  bool failPull = false;
  bool failPush = false;
  String? loginErrorMessage;
  Completer<void>? pushGate;
  List<rust.SyncDocument>? decryptedRemote;
  String? lastLoginServer;
  String? lastLoginUser;

  @override
  Future<rust.SyncSession> syncLogin({
    required String serverUrl,
    required String username,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    loginCalls++;
    lastLoginServer = serverUrl;
    lastLoginUser = username;
    if (loginErrorMessage != null) throw StateError(loginErrorMessage!);
    if (failLogin) throw StateError('login offline');
    return rust.SyncSession(
      username: username,
      token: 'tok-auto',
      serverUrl: serverUrl,
      expiresAtMs: 1900000000000,
    );
  }

  @override
  Future<void> syncPush({
    required rust.SyncSession session,
    required rust.EncryptedSnapshot snapshot,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    pushCalls++;
    if (failPush) throw StateError('network down');
    final gate = pushGate;
    if (gate != null) await gate.future;
    pushedSnapshots.add(snapshot);
  }

  @override
  Future<rust.EncryptedSnapshot?> syncPull({
    required rust.SyncSession session,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    pullCalls++;
    if (failPull) throw StateError('pull offline');
    return remoteSnapshot;
  }

  @override
  List<rust.SyncDocument> syncDecryptSnapshot({
    required String keyHex,
    required rust.EncryptedSnapshot snapshot,
  }) {
    final docs = decryptedRemote;
    if (docs != null && snapshot.ciphertextBase64.startsWith('remote:')) {
      return docs;
    }
    return super.syncDecryptSnapshot(keyHex: keyHex, snapshot: snapshot);
  }
}

Future<void> _waitFor(
  bool Function() predicate, {
  String reason = 'condition',
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timeout waiting for $reason');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _Env {
  _Env({
    required this.container,
    required this.db,
    required this.dir,
    required this.bridge,
    required this.secrets,
  });

  final ProviderContainer container;
  final AppDatabase db;
  final Directory dir;
  final _SyncBridge bridge;
  final FakeSecretStore secrets;

  Future<void> dispose() async {
    container.dispose();
    await db.closeDatabase();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<_Env> _openEnv({_SyncBridge? bridge}) async {
  final (db, dir) = await _openDb();
  final bridgeInstance = bridge ?? _SyncBridge();
  final secrets = FakeSecretStore();
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      audioEngineProvider.overrideWithValue(FakeAudioEngine()),
      platformServicesProvider.overrideWithValue(FakePlatformServices()),
      coreBridgeProvider.overrideWithValue(bridgeInstance),
      vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
      secretStoreProvider.overrideWithValue(secrets),
      storageRootProvider.overrideWithValue(dir.path),
    ],
  );
  return _Env(
    container: container,
    db: db,
    dir: dir,
    bridge: bridgeInstance,
    secrets: secrets,
  );
}

void _seedCreds(_Env env) {
  env.secrets.values['sync.serverUrl'] = 'https://sync.example.org';
  env.secrets.values['sync.username'] = 'alice';
  env.secrets.values['sync.password'] = 'pw';
}

const _remoteSnapshot = rust.EncryptedSnapshot(
  version: 1,
  nonceHex: '00',
  ciphertextBase64: 'remote:snapshot',
  createdAtMs: 1700000000000,
  deviceId: 'peer',
);

rust.CanonicalTrack _track({
  required String id,
  required String title,
  required List<String> artists,
  String? album,
  int? year,
  int durationMs = 210000,
  bool explicit = false,
}) => rust.CanonicalTrack(
  id: id,
  title: title,
  artists: artists,
  album: album,
  year: year,
  durationMs: BigInt.from(durationMs),
  isExplicit: explicit,
  hasCleanVersion: false,
  cacheStatus: rust.CacheStatus.downloaded,
  addedAtMs: 1700000000000,
  sourceHints: const {},
);

SmartRuleset _ruleset(
  List<SmartRule> rules, {
  SmartMatch match = SmartMatch.all,
}) => SmartRuleset(match: match, rules: rules);

SmartRule _rule(
  SmartRuleField field,
  SmartOperator operator, [
  String value = '',
  String value2 = '',
]) => SmartRule(field: field, operator: operator, value: value, value2: value2);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppSettings auto-sync', () {
    test('defaults, JSON round-trip and interval clamping', () {
      const defaults = AppSettingsState();
      expect(defaults.autoSyncEnabled, isFalse);
      expect(defaults.autoSyncIntervalMinutes, 30);

      final next = defaults.copyWith(
        autoSyncEnabled: true,
        autoSyncIntervalMinutes: 60,
      );
      final decoded = AppSettingsState.fromJson(
        (jsonDecode(jsonEncode(next.toJson())) as Map).cast<String, dynamic>(),
      );
      expect(decoded.autoSyncEnabled, isTrue);
      expect(decoded.autoSyncIntervalMinutes, 60);

      expect(
        AppSettingsState.fromJson(const {'autoSyncIntervalMinutes': 1})
            .autoSyncIntervalMinutes,
        kAutoSyncIntervalMinMinutes,
      );
      expect(
        AppSettingsState.fromJson(const {'autoSyncIntervalMinutes': 99999})
            .autoSyncIntervalMinutes,
        kAutoSyncIntervalMaxMinutes,
      );
      expect(
        AppSettingsState.fromJson(const <String, dynamic>{}).autoSyncEnabled,
        isFalse,
      );
    });

    test(
      'settings controller persists auto-sync switches and interval',
      () async {
        final env = await _openEnv();
        addTearDown(env.dispose);
        final settings = env.container.read(appSettingsProvider.notifier);
        await settings.load();
        await settings.setAutoSyncEnabled(true);
        await settings.setAutoSyncIntervalMinutes(99999);
        expect(
          env.container.read(appSettingsProvider).autoSyncIntervalMinutes,
          kAutoSyncIntervalMaxMinutes,
        );
        await settings.setAutoSyncIntervalMinutes(60);
        expect(
          env.container.read(appSettingsProvider).autoSyncIntervalMinutes,
          60,
        );

        final raw = await env.db.getSetting('app.settings');
        expect(raw, isNotNull);
        final stored = AppSettingsState.fromJson(
          (jsonDecode(raw!) as Map).cast<String, dynamic>(),
        );
        expect(stored.autoSyncEnabled, isTrue);
        expect(stored.autoSyncIntervalMinutes, 60);

        final restored = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(env.db),
            audioEngineProvider.overrideWithValue(FakeAudioEngine()),
            platformServicesProvider.overrideWithValue(FakePlatformServices()),
            coreBridgeProvider.overrideWithValue(env.bridge),
            vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
            secretStoreProvider.overrideWithValue(env.secrets),
            storageRootProvider.overrideWithValue(env.dir.path),
          ],
        );
        addTearDown(restored.dispose);
        await restored.read(appSettingsProvider.notifier).load();
        expect(restored.read(appSettingsProvider).autoSyncEnabled, isTrue);
        expect(restored.read(appSettingsProvider).autoSyncIntervalMinutes, 60);
      },
    );
  });

  group('Auto-sync controller', () {
    test('syncNow logs in, pulls+merges, pushes when local data changed, then skips push when unchanged', () async {
      final env = await _openEnv();
      addTearDown(env.dispose);
      _seedCreds(env);
      await env.db.upsertSyncDocument(
        'playlists',
        'p1',
        '{"name":"Mix"}',
        updatedAtMs: 1000,
      );
      await env.db.upsertSyncDocument(
        'tracks',
        't1',
        '{"title":"One"}',
        updatedAtMs: 2000,
      );
      env.bridge.remoteSnapshot = _remoteSnapshot;

      final controller = env.container.read(syncControllerProvider.notifier);
      expect(await controller.loadSavedCredentials(), isTrue);
      expect(await controller.hasSavedCredentials(), isTrue);
      expect(controller.savedUsername, 'alice');
      expect(controller.savedServerUrl, 'https://sync.example.org');

      expect(await controller.syncNow(), isTrue);
      expect(env.bridge.loginCalls, 1);
      expect(env.bridge.lastLoginUser, 'alice');
      expect(env.bridge.pullCalls, 1);
      expect(env.bridge.pushCalls, 1);
      expect(env.bridge.pushedSnapshots, hasLength(1));
      expect(
        env.bridge.pushedSnapshots.single.ciphertextBase64,
        contains('settings/theme'),
      );
      expect(
        env.bridge.pushedSnapshots.single.ciphertextBase64,
        contains('playlists/p1'),
      );

      final docs = await env.db.syncDocuments();
      final keys = docs.map((d) => '${d.collection}:${d.entityId}').toSet();
      expect(
        keys,
        containsAll(['playlists:p1', 'tracks:t1', 'settings:theme']),
      );

      var state = env.container.read(syncControllerProvider);
      expect(state.lastSyncedAtMs, isNotNull);
      expect(state.pendingSync, isFalse);
      expect(state.lastAutoSyncError, isNull);
      expect(state.autoSyncStatus, contains('отправлен'));
      final pushAt = jsonDecode(
        (await env.db.getSetting('sync.lastPushAtMs'))!,
      );
      final pullAt = jsonDecode(
        (await env.db.getSetting('sync.lastPullAtMs'))!,
      );
      expect(pushAt, isA<num>());
      expect(pullAt, isA<num>());
      expect(jsonDecode((await env.db.getSetting('sync.pending'))!), isFalse);

      // Second run: remote snapshot is already merged, local docs unchanged -> no push,
      // the existing session is reused (no extra login).
      expect(await controller.syncNow(), isTrue);
      expect(env.bridge.loginCalls, 1);
      expect(env.bridge.pullCalls, 2);
      expect(env.bridge.pushCalls, 1);
      state = env.container.read(syncControllerProvider);
      expect(state.autoSyncStatus, contains('изменений нет'));
      expect(state.pendingSync, isFalse);

      // New local change is detected without touching any writer.
      await env.db.upsertSyncDocument(
        'favorites',
        't2',
        '{}',
        updatedAtMs: 3000,
      );
      expect(await controller.refreshPendingState(), isTrue);
      expect(env.container.read(syncControllerProvider).pendingSync, isTrue);
      expect(await controller.syncNow(), isTrue);
      expect(env.bridge.pushCalls, 2);
      expect(env.container.read(syncControllerProvider).pendingSync, isFalse);
    });

    test(
      'failed push keeps pending state persisted and retries on next syncNow',
      () async {
        final env = await _openEnv();
        addTearDown(env.dispose);
        _seedCreds(env);
        await env.db.upsertSyncDocument(
          'playlists',
          'p1',
          '{"name":"Offline Mix"}',
          updatedAtMs: 5000,
        );
        env.bridge.failPush = true;

        final controller = env.container.read(syncControllerProvider.notifier);
        expect(await controller.syncNow(), isFalse);
        expect(env.bridge.pushCalls, 1);
        expect(env.bridge.pushedSnapshots, isEmpty);

        var state = env.container.read(syncControllerProvider);
        expect(state.pendingSync, isTrue);
        expect(state.lastAutoSyncError, contains('network down'));
        expect(jsonDecode((await env.db.getSetting('sync.pending'))!), isTrue);
        expect(
          (await env.db.getSetting('sync.lastAutoSyncError'))!,
          contains('network down'),
        );
        // No data loss: local documents remain intact while offline.
        expect(await env.db.syncDocuments(), hasLength(1));

        // Network returns: the queued change is retried and pushed.
        env.bridge.failPush = false;
        expect(await controller.syncNow(), isTrue);
        expect(env.bridge.pushCalls, 2);
        expect(env.bridge.pushedSnapshots, hasLength(1));
        state = env.container.read(syncControllerProvider);
        expect(state.pendingSync, isFalse);
        expect(state.lastAutoSyncError, isNull);
        expect(jsonDecode((await env.db.getSetting('sync.pending'))!), isFalse);
        expect(
          jsonDecode((await env.db.getSetting('sync.lastAutoSyncError'))!),
          isEmpty,
        );
      },
    );

    test(
      'missing saved credentials never throws and reports the reason',
      () async {
        final env = await _openEnv();
        addTearDown(env.dispose);
        await env.db.upsertSyncDocument(
          'playlists',
          'p1',
          '{"name":"Local"}',
          updatedAtMs: 1000,
        );
        final controller = env.container.read(syncControllerProvider.notifier);
        expect(await controller.hasSavedCredentials(), isFalse);
        expect(await controller.syncNow(), isFalse);
        expect(env.bridge.loginCalls, 0);
        expect(env.bridge.pushCalls, 0);
        final state = env.container.read(syncControllerProvider);
        expect(state.pendingSync, isTrue);
        expect(state.lastAutoSyncError, contains('учётных данных'));
        expect(state.autoSyncStatus, 'Синхронизация не настроена');
      },
    );

    test('timer starts only when enabled with saved credentials; resume retries pending', () async {
      final env = await _openEnv();
      addTearDown(env.dispose);
      final controller = env.container.read(syncControllerProvider.notifier);
      final settings = env.container.read(appSettingsProvider.notifier);

      await controller.startAutoSyncTimer();
      expect(controller.autoSyncTimerActive, isFalse);

      await settings.setAutoSyncEnabled(true);
      await controller.startAutoSyncTimer();
      expect(controller.autoSyncTimerActive, isFalse);

      _seedCreds(env);
      await controller.loadSavedCredentials();
      await controller.startAutoSyncTimer();
      expect(controller.autoSyncTimerActive, isTrue);
      controller.stopAutoSyncTimer();
      expect(controller.autoSyncTimerActive, isFalse);

      // Resume with auto-sync enabled performs a silent pull/push.
      await env.db.upsertSyncDocument(
        'playlists',
        'p1',
        '{"name":"Resume"}',
        updatedAtMs: 7000,
      );
      env.bridge.remoteSnapshot = _remoteSnapshot;
      await controller.onAppResumed();
      expect(env.bridge.pullCalls, 1);
      expect(env.bridge.pushCalls, 1);
      expect(env.container.read(syncControllerProvider).pendingSync, isFalse);

      // Resume with auto-sync disabled does nothing.
      await settings.setAutoSyncEnabled(false);
      await controller.onAppResumed();
      expect(env.bridge.pullCalls, 1);
      expect(env.bridge.pushCalls, 1);
    });

    test(
      'real playlist edits are detected, pushed and unchanged data is skipped',
      () async {
        final env = await _openEnv();
        addTearDown(env.dispose);
        _seedCreds(env);
        final controller = env.container.read(syncControllerProvider.notifier);
        expect(await controller.loadSavedCredentials(), isTrue);
        expect(await controller.refreshPendingState(), isFalse);

        final track = localTrack(id: 'pl-t1', title: 'Around The World');
        await env.db.upsertTracks([track]);
        final playlistId = await env.db.createPlaylist(
          name: 'Road Trip',
          description: 'Drive',
        );
        await env.db.addTrackToPlaylist(playlistId, track.id);

        expect(await controller.refreshPendingState(), isTrue);
        expect(env.container.read(syncControllerProvider).pendingSync, isTrue);

        expect(await controller.syncNow(), isTrue);
        expect(env.bridge.pushCalls, 1);
        final pushed = env.bridge.pushedSnapshots.single;
        expect(pushed.ciphertextBase64, contains('playlists/$playlistId'));
        final docs = await env.db.syncDocuments();
        final playlistDoc = docs.singleWhere(
          (d) => d.collection == 'playlists' && d.entityId == playlistId,
        );
        final payload =
            jsonDecode(playlistDoc.payloadJson) as Map<String, dynamic>;
        expect(payload['name'], 'Road Trip');
        expect(payload['description'], 'Drive');
        expect(payload['updated_at_ms'], playlistDoc.updatedAtMs);
        final tracks = payload['tracks'] as List;
        expect(tracks, hasLength(1));
        expect((tracks.single as Map)['track_id'], 'pl-t1');
        expect(env.container.read(syncControllerProvider).pendingSync, isFalse);
        expect(await controller.refreshPendingState(), isFalse);

        // Unchanged data: no redundant push.
        expect(await controller.syncNow(), isTrue);
        expect(env.bridge.pushCalls, 1);

        // Rename with the exact same updated_at_ms: the content digest must detect it.
        final tsRows = await env.db.selectRows(
          'SELECT updated_at_ms FROM playlists WHERE id = ?',
          [Variable<String>(playlistId)],
        );
        final sameTs = tsRows.first.read<int>('updated_at_ms');
        await env.db.customStatement(
          'UPDATE playlists SET name = ?, updated_at_ms = ? WHERE id = ?',
          ['Renamed Trip', sameTs, playlistId],
        );
        expect(await controller.refreshPendingState(), isTrue);
        expect(await controller.syncNow(), isTrue);
        expect(env.bridge.pushCalls, 2);
        final renamedDoc = (await env.db.syncDocuments()).singleWhere(
          (d) => d.collection == 'playlists' && d.entityId == playlistId,
        );
        final renamedPayload =
            jsonDecode(renamedDoc.payloadJson) as Map<String, dynamic>;
        expect(renamedPayload['name'], 'Renamed Trip');
        expect(renamedPayload['updated_at_ms'], sameTs);
        expect(env.container.read(syncControllerProvider).pendingSync, isFalse);
      },
    );

    test(
      'concurrent syncNow calls share one in-flight run and its result',
      () async {
        final env = await _openEnv();
        addTearDown(env.dispose);
        _seedCreds(env);
        await env.db.createPlaylist(name: 'Concurrent');
        final gate = Completer<void>();
        env.bridge.pushGate = gate;
        final controller = env.container.read(syncControllerProvider.notifier);
        expect(await controller.loadSavedCredentials(), isTrue);

        final first = controller.syncNow();
        final second = controller.syncNow(silent: true);
        final third = controller.syncNow();
        await _waitFor(
          () => env.bridge.pushCalls == 1,
          reason: 'push to start',
        );
        expect(env.bridge.pullCalls, 1);
        expect(env.bridge.loginCalls, 1);
        expect(env.container.read(syncControllerProvider).busy, isTrue);

        gate.complete();
        final results = await Future.wait([first, second, third]);
        expect(results, [true, true, true]);
        expect(env.bridge.pushCalls, 1);
        expect(env.bridge.pullCalls, 1);
        expect(env.bridge.loginCalls, 1);
        expect(env.bridge.pushedSnapshots, hasLength(1));
        expect(env.container.read(syncControllerProvider).busy, isFalse);
      },
    );

    test(
      'silent auto-sync failure keeps visible error and busy untouched',
      () async {
        final env = await _openEnv();
        addTearDown(env.dispose);
        _seedCreds(env);
        await env.db.createPlaylist(name: 'Offline');
        env.bridge.failPull = true;
        final controller = env.container.read(syncControllerProvider.notifier);
        expect(await controller.loadSavedCredentials(), isTrue);

        expect(await controller.syncNow(silent: true), isFalse);
        final state = env.container.read(syncControllerProvider);
        expect(state.error, isNull);
        expect(state.busy, isFalse);
        expect(state.lastAutoSyncError, contains('pull offline'));
        expect(state.autoSyncStatus, 'Ошибка синхронизации · повторим позже');
        expect(state.pendingSync, isTrue);
        expect(jsonDecode((await env.db.getSetting('sync.pending'))!), isTrue);
        expect(env.bridge.pushCalls, 0);
      },
    );

    test(
      'silent auth failure requires sign-in and never sets visible error',
      () async {
        final env = await _openEnv();
        addTearDown(env.dispose);
        _seedCreds(env);
        await env.db.createPlaylist(name: 'Auth');
        env.bridge.loginErrorMessage = '401 Unauthorized';
        final controller = env.container.read(syncControllerProvider.notifier);
        expect(await controller.loadSavedCredentials(), isTrue);

        expect(await controller.syncNow(silent: true), isFalse);
        final state = env.container.read(syncControllerProvider);
        expect(state.error, isNull);
        expect(state.busy, isFalse);
        expect(state.autoSyncStatus, 'Требуется вход в синхронизацию');
        expect(state.pendingSync, isTrue);
        expect(state.lastAutoSyncError, contains('401'));
      },
    );

    test(
      'auth failure reports sign-in required without forcing pending',
      () async {
        final env = await _openEnv();
        addTearDown(env.dispose);
        _seedCreds(env);
        env.bridge.loginErrorMessage = '401 Unauthorized';
        final controller = env.container.read(syncControllerProvider.notifier);
        expect(await controller.loadSavedCredentials(), isTrue);

        expect(await controller.syncNow(), isFalse);
        final state = env.container.read(syncControllerProvider);
        expect(state.autoSyncStatus, 'Требуется вход в синхронизацию');
        expect(state.pendingSync, isFalse);
        expect(state.busy, isFalse);
        expect(state.error, contains('401'));
        expect(jsonDecode((await env.db.getSetting('sync.pending'))!), isFalse);
        expect(env.bridge.pushCalls, 0);
      },
    );

    test(
      'remote playlist and favorite documents merge into live tables',
      () async {
        final env = await _openEnv();
        addTearDown(env.dispose);
        _seedCreds(env);
        await env.db.upsertTracks([
          localTrack(id: 'remote-t1', title: 'Remote Track'),
          localTrack(id: 'remote-t2', title: 'Second'),
        ]);
        env.bridge.remoteSnapshot = _remoteSnapshot;
        env.bridge.decryptedRemote = [
          rust.SyncDocument(
            collection: 'playlists',
            entityId: 'remote-pl',
            payloadJson: jsonEncode({
              'id': 'remote-pl',
              'name': 'Remote Mix',
              'description': 'from peer',
              'is_smart': false,
              'smart_rules_json': null,
              'updated_at_ms': 5000,
              'tracks': [
                {'track_id': 'remote-t2', 'position': 1, 'added_at_ms': 5000},
                {'track_id': 'remote-t1', 'position': 0, 'added_at_ms': 5000},
                {
                  'track_id': 'missing-track',
                  'position': 2,
                  'added_at_ms': 5000,
                },
              ],
            }),
            updatedAtMs: 5000,
            deleted: false,
          ),
          rust.SyncDocument(
            collection: 'favorites',
            entityId: 'remote-t1',
            payloadJson: jsonEncode({
              'track_id': 'remote-t1',
              'created_at_ms': 6000,
            }),
            updatedAtMs: 6000,
            deleted: false,
          ),
          rust.SyncDocument(
            collection: 'favorites',
            entityId: 'missing-track',
            payloadJson: jsonEncode({'created_at_ms': 6000}),
            updatedAtMs: 6000,
            deleted: false,
          ),
        ];
        final controller = env.container.read(syncControllerProvider.notifier);
        expect(await controller.loadSavedCredentials(), isTrue);

        expect(await controller.syncNow(), isTrue);
        var playlists = await env.db.playlists();
        expect(playlists, hasLength(1));
        expect(playlists.single.id, 'remote-pl');
        expect(playlists.single.name, 'Remote Mix');
        expect(playlists.single.description, 'from peer');
        expect(await env.db.playlistTrackIds('remote-pl'), [
          'remote-t1',
          'remote-t2',
        ]);
        expect(await env.db.favoriteTrackIds(), ['remote-t1']);

        // Deletion tombstones from a newer remote snapshot remove live rows.
        env.bridge.decryptedRemote = [
          rust.SyncDocument(
            collection: 'playlists',
            entityId: 'remote-pl',
            payloadJson: '{}',
            updatedAtMs: 10000,
            deleted: true,
          ),
          rust.SyncDocument(
            collection: 'favorites',
            entityId: 'remote-t1',
            payloadJson: '{}',
            updatedAtMs: 10000,
            deleted: true,
          ),
        ];
        expect(await controller.syncNow(), isTrue);
        playlists = await env.db.playlists();
        expect(playlists, isEmpty);
        expect(await env.db.playlistTrackIds('remote-pl'), isEmpty);
        expect(await env.db.favoriteTrackIds(), isEmpty);
      },
    );

    test(
      'local rewrite within the same millisecond still changes the digest',
      () async {
        final env = await _openEnv();
        addTearDown(env.dispose);
        _seedCreds(env);
        final controller = env.container.read(syncControllerProvider.notifier);
        expect(await controller.loadSavedCredentials(), isTrue);
        await env.db.upsertSyncDocument(
          'notes',
          'n1',
          '{"text":"a"}',
          updatedAtMs: 111,
        );
        expect(await controller.refreshPendingState(), isTrue);
        expect(await controller.syncNow(), isTrue);
        expect(env.bridge.pushCalls, 1);
        expect(await controller.refreshPendingState(), isFalse);

        await env.db.upsertSyncDocument(
          'notes',
          'n1',
          '{"text":"b"}',
          updatedAtMs: 111,
        );
        expect(await controller.refreshPendingState(), isTrue);
        expect(await controller.syncNow(), isTrue);
        expect(env.bridge.pushCalls, 2);
      },
    );
  });

  group('SmartRuleset', () {
    test('encodes and decodes schema v1 JSON', () {
      const ruleset = SmartRuleset(
        match: SmartMatch.any,
        rules: [
          SmartRule(
            field: SmartRuleField.title,
            operator: SmartOperator.contains,
            value: 'world',
          ),
          SmartRule(
            field: SmartRuleField.bpm,
            operator: SmartOperator.between,
            value: '110',
            value2: '130',
          ),
          SmartRule(
            field: SmartRuleField.favorite,
            operator: SmartOperator.equals,
            value: 'true',
          ),
        ],
      );
      final json = ruleset.toJson();
      expect(json['schema_version'], 1);
      expect(json['match'], 'any');
      expect((json['rules'] as List), hasLength(3));
      expect(((json['rules'] as List)[1] as Map)['value2'], '130');

      final encoded = ruleset.encode();
      final decoded = SmartRuleset.decodeStrict(encoded);
      expect(decoded.match, SmartMatch.any);
      expect(decoded.rules, hasLength(3));
      expect(decoded.rules[0].field, SmartRuleField.title);
      expect(decoded.rules[1].operator, SmartOperator.between);
      expect(decoded.rules[1].value2, '130');
      expect(decoded.encode(), encoded);

      expect(SmartRuleset.decode(null).rules, isEmpty);
      expect(SmartRuleset.decode('{"limit":10}').rules, isEmpty);
      expect(SmartRuleset.decode('not json').rules, isEmpty);
    });

    test('validates rule count, operators, numbers and booleans', () {
      final tooMany = SmartRuleset(
        rules: List.generate(
          SmartRuleset.maxRules + 1,
          (i) => SmartRule(
            field: SmartRuleField.title,
            operator: SmartOperator.contains,
            value: 'x$i',
          ),
        ),
      );
      expect(tooMany.validate(), isNotEmpty);
      expect(
        () => SmartRuleset.decodeStrict(jsonEncode(tooMany.toJson())),
        throwsFormatException,
      );

      const badOperator = SmartRuleset(
        rules: [
          SmartRule(
            field: SmartRuleField.title,
            operator: SmartOperator.greaterThan,
            value: 'a',
          ),
        ],
      );
      expect(badOperator.validate(), isNotEmpty);
      expect(
        () => SmartRuleset.decodeStrict(jsonEncode(badOperator.toJson())),
        throwsFormatException,
      );

      const badNumber = SmartRuleset(
        rules: [
          SmartRule(
            field: SmartRuleField.bpm,
            operator: SmartOperator.greaterThan,
            value: 'fast',
          ),
        ],
      );
      expect(badNumber.validate().single, contains('числом'));

      const reversedRange = SmartRuleset(
        rules: [
          SmartRule(
            field: SmartRuleField.bpm,
            operator: SmartOperator.between,
            value: '140',
            value2: '120',
          ),
        ],
      );
      expect(reversedRange.validate().single, contains('меньше нижней'));

      const badBoolean = SmartRuleset(
        rules: [
          SmartRule(
            field: SmartRuleField.explicit,
            operator: SmartOperator.equals,
            value: 'yes',
          ),
        ],
      );
      expect(badBoolean.validate(), isNotEmpty);

      const emptyValue = SmartRuleset(
        rules: [
          SmartRule(
            field: SmartRuleField.artist,
            operator: SmartOperator.contains,
          ),
        ],
      );
      expect(emptyValue.validate().single, contains('укажите значение'));

      expect(
        () => SmartRuleset.decodeStrict(
          '{"schema_version":2,"match":"all","rules":[]}',
        ),
        throwsFormatException,
      );
      expect(
        () => SmartRuleset.decodeStrict('not-json'),
        throwsFormatException,
      );
      expect(
        () => SmartRuleset.decodeStrict('{"schema_version":1,"match":"all"}'),
        throwsFormatException,
      );
      expect(const SmartRuleset(rules: []).validate(), isEmpty);
    });

    test('evaluates text, feature, boolean, favorite and history rules', () {
      final tracks = [
        _track(
          id: 'a',
          title: 'Around The World',
          artists: const ['Daft Punk'],
          album: 'Homework',
          year: 1997,
          durationMs: 429000,
        ),
        _track(
          id: 'b',
          title: 'Harder Better',
          artists: const ['Daft Punk'],
          album: 'Discovery',
          year: 2001,
          durationMs: 224000,
          explicit: true,
        ),
        _track(
          id: 'c',
          title: 'Lose Yourself',
          artists: const ['Eminem'],
          album: '8 Mile',
          year: 2002,
          durationMs: 326000,
          explicit: true,
        ),
        _track(
          id: 'd',
          title: 'Quiet Storm',
          artists: const ['Mobb Deep'],
          album: 'Murda Muzik',
          year: 1999,
          durationMs: 250000,
        ),
        _track(
          id: 'e',
          title: 'No Features',
          artists: const ['Artist E'],
          album: 'Album E',
          year: 2010,
          durationMs: 180000,
        ),
      ];
      final context = SmartEvaluationContext(
        tracks: tracks,
        features: const {
          'a': rust.TrackFeatures(bpm: 120, camelot: '8B', energy: 0.6),
          'b': rust.TrackFeatures(bpm: 128, camelot: '9A', energy: 0.9),
          'c': rust.TrackFeatures(bpm: 86, camelot: '4A', energy: 0.4),
          'd': rust.TrackFeatures(bpm: 95, camelot: '3A', energy: 0.2),
        },
        favoriteIds: const {'a'},
        playedRecentlyIds: const {'c'},
      );
      List<String> ids(SmartRuleset ruleset) =>
          context.evaluate(ruleset).map((t) => t.id).toList();

      expect(
        ids(
          _ruleset([
            _rule(SmartRuleField.title, SmartOperator.contains, 'around'),
          ]),
        ),
        ['a'],
      );
      expect(
        ids(
          _ruleset([
            _rule(SmartRuleField.artist, SmartOperator.contains, 'daft punk'),
          ]),
        ),
        ['a', 'b'],
      );
      expect(
        ids(
          _ruleset([
            _rule(SmartRuleField.title, SmartOperator.notContains, 'the'),
          ]),
        ),
        ['b', 'c', 'd', 'e'],
      );
      expect(
        ids(
          _ruleset([
            _rule(SmartRuleField.album, SmartOperator.equals, 'homework'),
          ]),
        ),
        ['a'],
      );
      expect(
        ids(
          _ruleset([
            _rule(SmartRuleField.bpm, SmartOperator.between, '110', '130'),
          ]),
        ),
        ['a', 'b'],
      );
      expect(
        ids(
          _ruleset([
            _rule(SmartRuleField.energy, SmartOperator.greaterThan, '0.5'),
          ]),
        ),
        ['a', 'b'],
      );
      expect(
        ids(
          _ruleset([
            _rule(SmartRuleField.explicit, SmartOperator.equals, 'true'),
          ]),
        ),
        ['b', 'c'],
      );
      expect(
        ids(
          _ruleset([
            _rule(SmartRuleField.favorite, SmartOperator.equals, 'true'),
          ]),
        ),
        ['a'],
      );
      expect(
        ids(
          _ruleset([
            _rule(SmartRuleField.playedRecently, SmartOperator.equals, 'true'),
          ]),
        ),
        ['c'],
      );
      // Missing feature data never matches numeric rules (track e has no features).
      expect(
        ids(
          _ruleset([_rule(SmartRuleField.bpm, SmartOperator.lessThan, '200')]),
        ),
        ['a', 'b', 'c', 'd'],
      );
      expect(
        ids(
          _ruleset([_rule(SmartRuleField.camelot, SmartOperator.equals, '8B')]),
        ),
        ['a'],
      );
      expect(
        ids(
          _ruleset([
            _rule(SmartRuleField.year, SmartOperator.greaterThan, '2000'),
          ]),
        ),
        ['b', 'c', 'e'],
      );

      // match all
      expect(
        ids(
          _ruleset([
            _rule(SmartRuleField.artist, SmartOperator.contains, 'daft punk'),
            _rule(SmartRuleField.energy, SmartOperator.greaterThan, '0.8'),
          ]),
        ),
        ['b'],
      );
      // match any
      expect(
        ids(
          _ruleset([
            _rule(SmartRuleField.artist, SmartOperator.contains, 'eminem'),
            _rule(SmartRuleField.favorite, SmartOperator.equals, 'true'),
          ], match: SmartMatch.any),
        ),
        ['a', 'c'],
      );
      // Empty and invalid rulesets match nothing.
      expect(ids(const SmartRuleset()), isEmpty);
      expect(
        ids(
          _ruleset([
            _rule(SmartRuleField.bpm, SmartOperator.greaterThan, 'fast'),
          ]),
        ),
        isEmpty,
      );
    });
  });

  group('Smart playlists controller', () {
    test('create smart playlist, save rules, evaluate tracks and reject invalid rules', () async {
      final env = await _openEnv();
      addTearDown(env.dispose);
      await env.db.upsertTracks([
        localTrack(id: 't1', title: 'Around The World'),
        localTrack(id: 't2', title: 'Chill Vibes'),
      ]);
      await env.db.saveFeatures('t1', bpm: 128, camelot: '8B', energy: 0.8);
      await env.db.saveFeatures('t2', bpm: 90, camelot: '4A', energy: 0.3);
      await env.db.toggleFavorite('t1');

      final controller = env.container.read(
        playlistsControllerProvider.notifier,
      );
      await controller.load();
      final id = await controller.createPlaylist('Smart Mix', isSmart: true);
      expect(id, isNotNull);
      var state = env.container.read(playlistsControllerProvider);
      expect(state.selected?.isSmart, isTrue);
      expect(state.tracks, isEmpty);

      final errors = await controller.saveSmartRules(
        _ruleset([
          _rule(SmartRuleField.favorite, SmartOperator.equals, 'true'),
        ]),
      );
      expect(errors, isEmpty);
      final stored = (await env.db.playlists()).singleWhere((x) => x.id == id);
      expect(stored.smartRulesJson, contains('"schema_version":1'));
      expect(stored.smartRulesJson, contains('"field":"favorite"'));
      state = env.container.read(playlistsControllerProvider);
      expect(state.tracks.map((t) => t.id), ['t1']);
      expect(state.smartRuleErrors, isEmpty);

      // Invalid rules are rejected without overwriting the stored ruleset.
      final invalid = await controller.saveSmartRules(
        _ruleset([
          _rule(SmartRuleField.bpm, SmartOperator.greaterThan, 'fast'),
        ]),
      );
      expect(invalid, isNotEmpty);
      expect(
        (await env.db.playlists())
            .singleWhere((x) => x.id == id)
            .smartRulesJson,
        stored.smartRulesJson,
      );

      // Play history feeds the played_recently rule.
      final now = DateTime.now().millisecondsSinceEpoch;
      await env.db.recordPlayEvent(
        rust.PlaybackHistoryEvent(
          trackId: 't2',
          startedAtMs: now,
          msPlayed: BigInt.from(30000),
          completed: false,
          skippedEarly: true,
          context: 'test',
        ),
      );
      await controller.saveSmartRules(
        _ruleset([
          _rule(SmartRuleField.playedRecently, SmartOperator.equals, 'true'),
        ]),
      );
      expect(
        env.container.read(playlistsControllerProvider).tracks.map((t) => t.id),
        ['t2'],
      );

      // Smart playlist tracks cannot be reordered or removed manually.
      await controller.moveTrack(0, 1);
      await controller.removeTrack('t2');
      expect(
        env.container.read(playlistsControllerProvider).tracks.map((t) => t.id),
        ['t2'],
      );
    });
  });

  group('Smart playlist UI', () {
    testWidgets(
      'smart editor adds a rule, previews live, saves JSON and filters tracks',
      (tester) async {
        final h = (await tester.runAsync(createHarness))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        late String playlistId;
        await tester.runAsync(() async {
          await h.db.upsertTracks([
            localTrack(id: 't1', title: 'Around The World'),
            localTrack(id: 't2', title: 'Chill Vibes'),
          ]);
          await h.db.saveFeatures('t1', bpm: 128, camelot: '8B', energy: 0.8);
          await h.db.saveFeatures('t2', bpm: 90, camelot: '4A', energy: 0.3);
          playlistId = await h.db.createPlaylist(
            name: 'Smart Mix',
            isSmart: true,
            smartRulesJson: const SmartRuleset().encode(),
          );
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: h.overrides(),
            child: MaterialApp(
              theme: OmniTheme.dark(),
              home: const PlaylistsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(PlaylistsPage)),
        );
        final playlist = (await tester.runAsync(() => h.db.playlists()))!
            .firstWhere((x) => x.id == playlistId);
        await tester.runAsync(
          () => container
              .read(playlistsControllerProvider.notifier)
              .openPlaylist(playlist),
        );
        await tester.pumpAndSettle();

        final scrollable = find.byType(Scrollable).first;
        Future<void> reveal(Key key) async {
          await tester.scrollUntilVisible(
            find.byKey(key),
            160,
            scrollable: scrollable,
          );
          await tester.pumpAndSettle();
        }

        await reveal(const ValueKey('playlist-smart-editor'));
        expect(find.byKey(const ValueKey('smart-empty-hint')), findsOneWidget);
        expect(find.text('Подходит треков: 0'), findsOneWidget);

        await reveal(const ValueKey('playlist-smart-add-rule'));
        await tester.tap(find.byKey(const ValueKey('playlist-smart-add-rule')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('smart-rule-0')), findsOneWidget);

        await reveal(const ValueKey('smart-rule-0-value'));
        await tester.enterText(
          find.byKey(const ValueKey('smart-rule-0-value')),
          'around',
        );
        await tester.pumpAndSettle();
        expect(find.text('Подходит треков: 1'), findsOneWidget);
        expect(find.byKey(const ValueKey('smart-errors')), findsNothing);

        await reveal(const ValueKey('playlist-smart-save'));
        await tester.tap(find.byKey(const ValueKey('playlist-smart-save')));
        await tester.pumpAndSettle();

        final stored = (await tester.runAsync(() => h.db.playlists()))!
            .firstWhere((x) => x.id == playlistId);
        final encoded = stored.smartRulesJson ?? '';
        expect(encoded, contains('"schema_version":1'));
        expect(encoded, contains('"match":"all"'));
        expect(encoded, contains('"field":"title"'));
        expect(encoded, contains('"operator":"contains"'));
        expect(encoded, contains('"value":"around"'));
        expect(
          container.read(playlistsControllerProvider).tracks.map((t) => t.id),
          ['t1'],
        );

        await reveal(const ValueKey('playlist-track-t1'));
        expect(find.byKey(const ValueKey('playlist-track-t1')), findsOneWidget);
        expect(find.byKey(const ValueKey('playlist-track-t2')), findsNothing);
        // Smart playlists do not expose manual reorder/remove controls.
        expect(
          find.byKey(const ValueKey('playlist-track-t1-remove')),
          findsNothing,
        );

        // Adding an incomplete rule shows a validation error and blocks saving.
        await reveal(const ValueKey('playlist-smart-add-rule'));
        await tester.tap(find.byKey(const ValueKey('playlist-smart-add-rule')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('smart-rule-1')), findsOneWidget);
        await reveal(const ValueKey('playlist-smart-save'));
        await tester.tap(find.byKey(const ValueKey('playlist-smart-save')));
        await tester.pumpAndSettle();
        await reveal(const ValueKey('smart-errors'));
        expect(find.byKey(const ValueKey('smart-errors')), findsOneWidget);
        expect(find.textContaining('укажите значение'), findsWidgets);
        expect(
          (await tester.runAsync(() => h.db.playlists()))!
              .firstWhere((x) => x.id == playlistId)
              .smartRulesJson,
          encoded,
        );
      },
    );

    testWidgets('create playlist card allows creating a smart playlist', (
      tester,
    ) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      await tester.pumpWidget(
        ProviderScope(
          overrides: h.overrides(),
          child: MaterialApp(
            theme: OmniTheme.dark(),
            home: const PlaylistsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('playlists-name')),
        'Rules Only',
      );
      await tester.tap(find.byKey(const ValueKey('playlists-smart-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('playlists-create')));
      await tester.pumpAndSettle();

      final playlists = (await tester.runAsync(() => h.db.playlists()))!;
      expect(playlists, hasLength(1));
      expect(playlists.single.name, 'Rules Only');
      expect(playlists.single.isSmart, isTrue);
      expect(playlists.single.smartRulesJson, contains('"schema_version":1'));
      final scrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('playlist-smart-editor')),
        200,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('playlist-smart-editor')),
        findsOneWidget,
      );
    });
  });

  group('Sync page auto-sync card', () {
    testWidgets(
      'switch, interval chips and «sync now» drive settings and controller',
      (tester) async {
        final h = (await tester.runAsync(createHarness))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        await tester.runAsync(
          () => h.db.upsertSyncDocument(
            'playlists',
            'p1',
            '{"name":"Pending"}',
            updatedAtMs: 1234,
          ),
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: h.overrides(),
            child: MaterialApp(theme: OmniTheme.dark(), home: const SyncPage()),
          ),
        );
        await tester.pumpAndSettle();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(SyncPage)),
        );
        final scrollable = find.byType(Scrollable).first;
        Future<void> reveal(Key key) async {
          await tester.scrollUntilVisible(
            find.byKey(key),
            200,
            scrollable: scrollable,
          );
          await tester.pumpAndSettle();
        }

        await reveal(const ValueKey('settings-auto-sync'));
        expect(container.read(appSettingsProvider).autoSyncEnabled, isFalse);
        await tester.tap(find.byKey(const ValueKey('settings-auto-sync')));
        await tester.pumpAndSettle();
        expect(container.read(appSettingsProvider).autoSyncEnabled, isTrue);

        await reveal(const ValueKey('sync-auto-interval-60'));
        await tester.tap(find.byKey(const ValueKey('sync-auto-interval-60')));
        await tester.pumpAndSettle();
        expect(container.read(appSettingsProvider).autoSyncIntervalMinutes, 60);

        await reveal(const ValueKey('sync-now'));
        await tester.tap(find.byKey(const ValueKey('sync-now')));
        await tester.pumpAndSettle();
        final state = container.read(syncControllerProvider);
        expect(state.lastAutoSyncError, contains('учётных данных'));
        await reveal(const ValueKey('sync-auto-pending'));
        expect(find.byKey(const ValueKey('sync-auto-pending')), findsOneWidget);
        await reveal(const ValueKey('sync-auto-error'));
        expect(find.byKey(const ValueKey('sync-auto-error')), findsOneWidget);
      },
    );
  });
}
