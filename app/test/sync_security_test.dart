import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/core/app_intents.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/sync/sync_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';

String _readMigration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

Future<(AppDatabase, Directory)> _openDb() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-sync-sec-');
  final migrations = parseMigrations({
    '0001_initial.sql': _readMigration('0001_initial.sql'),
    '0002_sprints_2_7.sql': _readMigration('0002_sprints_2_7.sql'),
  });
  final (db, report) = await AppDatabase.open(
    p.join(dir.path, 'omnimusic.sqlite'),
    migrations,
    backupDir: p.join(dir.path, 'backups'),
  );
  expect(report.toVersion, 2);
  return (db, dir);
}

class _SecurityBridge extends FakeCoreBridge {
  String? registerTlsMode;
  String? registerTlsPin;
  String? loginTlsMode;
  String? loginTlsPin;
  String? pushTlsMode;
  String? pullTlsMode;
  String? probeMode;
  String? probePin;
  int probeCalls = 0;
  String probeResult =
      '{"spki_sha256_hex":"ab12","subject":"CN=OmniMusic","issuer":"CN=OmniMusic","not_before_ms":1,"not_after_ms":2}';
  int lanStartCalls = 0;
  bool? lanStartUseTls;
  bool? lanStartBindLan;
  String? lanStartPairing;
  String? clientPairingUsed;
  String? clientMethod;
  String lanPairingValue =
      '{"peerId":"peer-1","lanToken":"${'ab' * 32}","certFingerprint":"cd34"}';

  @override
  String lanPairingGenerate() => lanPairingValue;

  @override
  String lanPairingParse({required String pairingJson}) {
    final decoded = jsonDecode(pairingJson) as Map;
    return jsonEncode({
      'peerId': decoded['peerId'],
      'lanToken': decoded['lanToken'],
      if ((decoded['certFingerprint'] ?? '').toString().isNotEmpty)
        'certFingerprint': decoded['certFingerprint'],
    });
  }

  @override
  Future<void> syncRegisterTls({
    required String serverUrl,
    required String username,
    required String password,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    registerTlsMode = tlsMode;
    registerTlsPin = tlsPinSha256;
  }

  @override
  Future<rust.SyncSession> syncLoginTls({
    required String serverUrl,
    required String username,
    required String password,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    loginTlsMode = tlsMode;
    loginTlsPin = tlsPinSha256;
    return rust.SyncSession(
      token: 'tok-tls',
      username: username,
      serverUrl: serverUrl,
      expiresAtMs: null,
    );
  }

  @override
  Future<void> syncPushTls({
    required rust.SyncSession session,
    required rust.EncryptedSnapshot snapshot,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    pushTlsMode = tlsMode;
  }

  @override
  Future<rust.EncryptedSnapshot?> syncPullTls({
    required rust.SyncSession session,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    pullTlsMode = tlsMode;
    return null;
  }

  @override
  Future<String> syncProbeTls({
    required String serverUrl,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    probeCalls++;
    probeMode = tlsMode;
    probePin = tlsPinSha256;
    return probeResult;
  }

  @override
  Future<String> lanServerStartAuth({
    required int port,
    required rust.LanPlaybackState initial,
    String? pairingJson,
    bool bindLan = true,
    bool useTls = false,
  }) async {
    lanStartCalls++;
    lanStartUseTls = useTls;
    lanStartBindLan = bindLan;
    lanStartPairing = pairingJson;
    lanState = initial;
    lanRunning = true;
    return jsonEncode({
      'addr': '0.0.0.0:$port',
      'pairing': pairingJson ?? lanPairingValue,
    });
  }

  @override
  Future<rust.LanPlaybackState> lanClientGetStateAuth({
    required String addr,
    String? pairingJson,
  }) async {
    clientMethod = 'get';
    clientPairingUsed = pairingJson;
    return rust.LanPlaybackState(
      trackId: 't',
      positionMs: BigInt.from(1),
      isPlaying: false,
      volume: 1,
      queue: const [],
      updatedAtMs: 1,
      hostName: 'Peer',
      jamMode: false,
    );
  }

  @override
  Future<rust.LanPlaybackState> lanClientSetStateAuth({
    required String addr,
    required rust.LanPlaybackState state,
    String? pairingJson,
  }) async {
    clientMethod = 'set';
    clientPairingUsed = pairingJson;
    lanState = state;
    return state;
  }

  @override
  Future<rust.ClockSync> lanClientPingAuth({
    required String addr,
    String? pairingJson,
  }) async {
    clientMethod = 'ping';
    clientPairingUsed = pairingJson;
    return rust.ClockSync(
      rttMs: BigInt.from(5),
      offsetMs: 1,
      serverTimeMs: 1700000000000,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('TLS settings persist, probe returns certificate and sync calls carry mode/pin', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bridge = _SecurityBridge();
    final secrets = FakeSecretStore();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioEngineProvider.overrideWithValue(FakeAudioEngine()),
        platformServicesProvider.overrideWithValue(FakePlatformServices()),
        coreBridgeProvider.overrideWithValue(bridge),
        vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
        secretStoreProvider.overrideWithValue(secrets),
        storageRootProvider.overrideWithValue(dir.path),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(syncControllerProvider.notifier);

    await controller.setTlsSettings(mode: 'pinned', pin: 'AB:CD:EF');
    expect(secrets.values['sync.tlsMode'], 'pinned');
    expect(secrets.values['sync.tlsPin'], 'ABCDEF');

    await controller.probeTls('https://sync.example.org');
    expect(bridge.probeCalls, 1);
    expect(bridge.probeMode, 'pinned');
    expect(bridge.probePin, 'ABCDEF');
    expect(container.read(syncControllerProvider).tlsProbe, contains('ab12'));
    expect(
      container.read(syncControllerProvider).info,
      contains('SPKI SHA-256: ab12'),
    );

    expect(
      await controller.register('https://sync.example.org', 'alice', 'pw'),
      isTrue,
    );
    expect(bridge.registerTlsMode, 'pinned');
    expect(bridge.registerTlsPin, 'ABCDEF');

    final session = await controller.login(
      'https://sync.example.org',
      'alice',
      'pw',
    );
    expect(session?.token, 'tok-tls');
    expect(bridge.loginTlsMode, 'pinned');
    expect(bridge.loginTlsPin, 'ABCDEF');

    await controller.push('https://sync.example.org', 'alice', 'pw');
    expect(bridge.pushTlsMode, 'pinned');
    await controller.pull('https://sync.example.org', 'alice', 'pw');
    expect(bridge.pullTlsMode, 'pinned');

    // Reopening the screen restores the persisted settings into state.
    final restored = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioEngineProvider.overrideWithValue(FakeAudioEngine()),
        platformServicesProvider.overrideWithValue(FakePlatformServices()),
        coreBridgeProvider.overrideWithValue(bridge),
        vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
        secretStoreProvider.overrideWithValue(secrets),
        storageRootProvider.overrideWithValue(dir.path),
      ],
    );
    addTearDown(restored.dispose);
    await restored
        .read(syncControllerProvider.notifier)
        .loadPersistedSecuritySettings();
    expect(restored.read(syncControllerProvider).tlsMode, 'pinned');
    expect(restored.read(syncControllerProvider).tlsPin, 'ABCDEF');
  });

  test(
    'LAN server uses pairing auth, TLS flag and clients send the pairing',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = _SecurityBridge();
      final secrets = FakeSecretStore();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          audioEngineProvider.overrideWithValue(FakeAudioEngine()),
          platformServicesProvider.overrideWithValue(FakePlatformServices()),
          coreBridgeProvider.overrideWithValue(bridge),
          vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
          secretStoreProvider.overrideWithValue(secrets),
          storageRootProvider.overrideWithValue(dir.path),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(syncControllerProvider.notifier);

      await controller.lanStart(8765, 'Host', useTls: true);
      expect(container.read(syncControllerProvider).error, isNull);
      expect(bridge.lanStartCalls, 1);
      expect(bridge.lanStartUseTls, isTrue);
      expect(bridge.lanStartBindLan, isTrue);
      expect(bridge.lanStartPairing, bridge.lanPairingValue);
      final started = container.read(syncControllerProvider);
      expect(started.lanPairing, bridge.lanPairingValue);
      expect(started.lanTls, isTrue);
      expect(secrets.values['lan.serverPairing'], bridge.lanPairingValue);

      final peerPairing = jsonEncode({
        'peerId': 'host-2',
        'lanToken': 'cd' * 32,
        'certFingerprint': 'ef56',
      });
      await controller.setPeer('192.168.1.20:8765', pairingJson: peerPairing);
      expect(
        container.read(syncControllerProvider).peerPairing,
        contains('host-2'),
      );
      expect(
        jsonDecode(secrets.values['lan.peerPairings'] ?? '{}'),
        contains('192.168.1.20:8765'),
      );

      await controller.lanGet('192.168.1.20:8765');
      expect(bridge.clientMethod, 'get');
      expect(bridge.clientPairingUsed, contains('host-2'));
      await controller.lanPing('192.168.1.20:8765');
      expect(bridge.clientMethod, 'ping');
      expect(bridge.clientPairingUsed, contains('host-2'));
    },
  );

  test('pairing QR URI carries the base64url pairing payload', () {
    final pairing = jsonEncode({
      'peerId': 'peer-qr',
      'lanToken': 'ab' * 32,
      'certFingerprint': 'cd34',
    });
    final encoded = base64Url.encode(utf8.encode(pairing)).replaceAll('=', '');
    final action = parseOmniUri(
      'omnimusic://pair?addr=192.168.1.50&port=8765&pairing=$encoded',
    ) as OmniPairIntent?;
    expect(action, isNotNull);
    expect(action!.addr, '192.168.1.50');
    expect(action.port, 8765);
    expect(action.pairingJson, pairing);

    // Legacy QR codes without a pairing payload still parse.
    final legacy = parseOmniUri(
      'omnimusic://pair?addr=192.168.1.50&port=8765',
    ) as OmniPairIntent?;
    expect(legacy?.pairingJson, isNull);
  });

  test(
    'Handoff rejects a changed peer fingerprint and revoke forgets the device',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = _SecurityBridge();
      final secrets = FakeSecretStore();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          audioEngineProvider.overrideWithValue(FakeAudioEngine()),
          platformServicesProvider.overrideWithValue(FakePlatformServices()),
          coreBridgeProvider.overrideWithValue(bridge),
          vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
          secretStoreProvider.overrideWithValue(secrets),
          storageRootProvider.overrideWithValue(dir.path),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(syncControllerProvider.notifier);

      final pairingA = jsonEncode({
        'peerId': 'host-a',
        'lanToken': 'aa' * 32,
        'certFingerprint': 'aa11',
      });
      await controller.setPeer('192.168.1.30:8765', pairingJson: pairingA);
      await controller.handoffTo('192.168.1.30:8765');
      expect(container.read(syncControllerProvider).error, isNull);
      expect(bridge.clientMethod, 'set');
      final stored = await db.syncPeerByAddress('192.168.1.30:8765');
      expect(stored?['fingerprint'], 'aa11');

      // Same address, different certificate fingerprint → Handoff must refuse before sending state.
      bridge.clientMethod = null;
      final pairingB = jsonEncode({
        'peerId': 'host-a',
        'lanToken': 'aa' * 32,
        'certFingerprint': 'bb22',
      });
      await controller.setPeer('192.168.1.30:8765', pairingJson: pairingB);
      await controller.handoffTo('192.168.1.30:8765');
      expect(
        container.read(syncControllerProvider).error,
        contains('отпечаток'),
      );
      expect(bridge.clientMethod, isNull);

      // Revoking removes the stored peer + pairing; a new handoff is possible again.
      await controller.revokePeer('192.168.1.30:8765');
      expect(await db.syncPeerByAddress('192.168.1.30:8765'), isNull);
      final storedMap =
          jsonDecode(secrets.values['lan.peerPairings'] ?? '{}') as Map;
      expect(storedMap.containsKey('192.168.1.30:8765'), isFalse);

      await controller.setPeer('192.168.1.30:8765', pairingJson: pairingB);
      await controller.handoffTo('192.168.1.30:8765');
      expect(container.read(syncControllerProvider).error, isNull);
      expect(bridge.clientMethod, 'set');
      final refreshed = await db.syncPeerByAddress('192.168.1.30:8765');
      expect(refreshed?['fingerprint'], 'bb22');
    },
  );

  test(
    'rotateServerPairing restarts a running server with a fresh pairing',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = _SecurityBridge();
      final secrets = FakeSecretStore();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          audioEngineProvider.overrideWithValue(FakeAudioEngine()),
          platformServicesProvider.overrideWithValue(FakePlatformServices()),
          coreBridgeProvider.overrideWithValue(bridge),
          vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
          secretStoreProvider.overrideWithValue(secrets),
          storageRootProvider.overrideWithValue(dir.path),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(syncControllerProvider.notifier);

      await controller.lanStart(8765, 'Host');
      expect(container.read(syncControllerProvider).lanRunning, isTrue);
      expect(
        container.read(syncControllerProvider).lanPairing,
        bridge.lanPairingValue,
      );

      final freshPairing = jsonEncode({
        'peerId': 'peer-2',
        'lanToken': 'ff' * 32,
      });
      bridge.lanPairingValue = freshPairing;
      await controller.rotateServerPairing(port: 8765, hostName: 'Host');
      expect(bridge.lanStartCalls, 2);
      expect(container.read(syncControllerProvider).lanPairing, freshPairing);
      expect(secrets.values['lan.serverPairing'], freshPairing);
    },
  );
}
