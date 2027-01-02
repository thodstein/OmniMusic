import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/theme.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/radio/radio_catalog.dart';
import 'package:omnimusic/features/settings/sources_controller.dart';
import 'package:omnimusic/features/settings/sources_settings_section.dart';
import 'package:omnimusic/features/vpn/vpn_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';
import 'support/harness.dart';

const _validQobuzToken = 'qobuz-token';
const _validQobuzEmail = 'q@example.com';
const _validQobuzAppId = '123456789';
const _validQobuzAppSecret = '0123456789abcdef0123456789abcdef';
const _validMonoSession = '1234567890.abcdefgh.ijklmnop';

Future<Harness> _createHarness(FakeCoreBridge bridge) async {
  final tempDir = Directory.systemTemp.createTempSync(
    'omnimusic-sources-widget-test-',
  );
  final migrations = <String, String>{};
  for (final entity in Directory('../shared/db_migrations').listSync()) {
    if (entity is File && entity.path.endsWith('.sql')) {
      migrations[p.basename(entity.path)] = entity.readAsStringSync();
    }
  }
  final (db, _) = await AppDatabase.open(
    p.join(tempDir.path, 'omnimusic.sqlite'),
    parseMigrations(migrations),
    backupDir: p.join(tempDir.path, 'backups'),
  );
  final radioJson = File('../assets/radio_stations_fallback.json')
      .readAsStringSync();
  return Harness(
    bridge: bridge,
    engine: FakeAudioEngine(),
    secrets: FakeVpnSecretStore(),
    db: db,
    tempDir: tempDir,
    radio: parseRadioCatalog(radioJson),
  );
}

rust.CanonicalTrack _catalogTrack(
  String id,
  String title, {
  Map<String, String> hints = const {'deezer': '1'},
}) {
  return rust.CanonicalTrack(
    id: id,
    title: title,
    artists: const ['Daft Punk'],
    album: 'Homework',
    durationMs: BigInt.from(180000),
    isExplicit: false,
    hasCleanVersion: false,
    cacheStatus: rust.CacheStatus.metadata,
    addedAtMs: 1700000000000,
    sourceHints: hints,
  );
}

/// Test double for the Rust source registry: records every call and mirrors the exact
/// `sourcesStatusJson` contract while keeping session flags in sync like the core does.
class _SourcesFakeBridge extends FakeCoreBridge {
  List<String> cascadeOrder = [...kDefaultCascadeOrder];
  bool deezerLoggedIn = false;
  String? deezerName;
  String? deezerOffer;
  bool deezerPremium = false;
  String? deezerStatusError;
  bool qobuzConfigured = false;
  String? qobuzEmail;
  bool monochromeConfigured = false;
  bool monochromeSessionConfigured = false;
  List<String> monochromeServers = const [];
  String monochromeBaseUrl = 'https://mono.example.org';
  bool jiosaavnEnabled = true;
  bool muzofondEnabled = true;
  bool audiusEnabled = true;
  int relaysCount = 4;
  bool previewEnabled = true;
  bool soundcloudEnabled = true;
  bool bandcampEnabled = true;

  String? configureError;
  String? deezerLoginError;
  bool failDeezerWithoutProxy = false;
  String? qobuzLoginError;
  String? qobuzTokenError;
  String? qobuzRawResponse;
  Completer<void>? configureGate;

  String deezerAccountName = 'Test User';
  String deezerAccountOffer = 'PREMIUM';
  bool deezerAccountPremium = true;
  String qobuzTokenEmail = 'user@example.com';

  List<rust.CanonicalTrack> flowTracks = const [];
  List<rust.CanonicalTrack> chartTracks = const [];

  final List<Map<String, String>> configureCalls = [];
  final List<Map<String, Object?>> deezerLoginCalls = [];
  final List<Map<String, Object?>> qobuzLoginCalls = [];
  final List<Map<String, Object?>> qobuzTokenCalls = [];
  final List<Map<String, Object?>> flowCalls = [];
  final List<Map<String, Object?>> chartsCalls = [];
  int deezerLogoutCalls = 0;
  int qobuzLogoutCalls = 0;
  int statusCalls = 0;

  String buildStatusJson() => jsonEncode({
    'cascade_order': cascadeOrder,
    'deezer': {
      'enabled': true,
      'logged_in': deezerLoggedIn,
      'name': deezerName,
      'offer': deezerOffer,
      'premium': deezerPremium,
      'error': deezerStatusError,
    },
    'qobuz': {
      'enabled': true,
      'configured': qobuzConfigured,
      'email': qobuzEmail,
    },
    'monochrome': {
      'enabled': true,
      'configured': monochromeConfigured,
      'session_configured': monochromeSessionConfigured,
      'servers': monochromeServers,
      'base_url': monochromeBaseUrl,
    },
    'jiosaavn': {'enabled': jiosaavnEnabled, 'base_url': 'https://saavn.dev'},
    'muzofond': {'enabled': muzofondEnabled, 'base_url': 'https://muzofond.fm'},
    'audius': {'enabled': audiusEnabled, 'base_url': 'https://api.audius.co'},
    'soundcloud': {'enabled': soundcloudEnabled},
    'bandcamp': {'enabled': bandcampEnabled},
    'relays': {'count': relaysCount},
    'preview': {'enabled': previewEnabled},
  });

  static List<String> _decodeServers(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const [];
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is List) {
        return [
          for (final item in decoded)
            if (item != null && item.toString().trim().isNotEmpty)
              item.toString().trim(),
        ];
      }
    } catch (_) {
      return const [];
    }
    return const [];
  }

  @override
  Future<String> sourcesConfigure({
    required String qobuzToken,
    required String qobuzEmail,
    required String qobuzAppId,
    required String qobuzAppSecret,
    required String monochromeSession,
    required String monochromeServersJson,
    required String deezerArl,
  }) async {
    configureCalls.add({
      'qobuzToken': qobuzToken,
      'qobuzEmail': qobuzEmail,
      'qobuzAppId': qobuzAppId,
      'qobuzAppSecret': qobuzAppSecret,
      'monochromeSession': monochromeSession,
      'monochromeServersJson': monochromeServersJson,
      'deezerArl': deezerArl,
    });
    if (configureGate != null) await configureGate!.future;
    if (configureError != null) throw Exception(configureError!);
    qobuzConfigured = qobuzToken.trim().isNotEmpty;
    this.qobuzEmail = qobuzEmail.trim().isEmpty ? null : qobuzEmail.trim();
    monochromeSessionConfigured = monochromeSession.trim().isNotEmpty;
    monochromeServers = _decodeServers(monochromeServersJson);
    monochromeConfigured =
        monochromeSessionConfigured || monochromeServers.isNotEmpty;
    return buildStatusJson();
  }

  @override
  String sourcesStatusJson() {
    statusCalls++;
    return buildStatusJson();
  }

  @override
  Future<String> deezerLogin({
    required String arl,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    deezerLoginCalls.add({'arl': arl, 'mode': mode, 'socksPort': socksPort});
    if (deezerLoginError != null) throw Exception(deezerLoginError!);
    if (failDeezerWithoutProxy && socksPort == null) {
      throw Exception('Deezer недоступен без VPN');
    }
    deezerLoggedIn = true;
    deezerName = deezerAccountName;
    deezerOffer = deezerAccountOffer;
    deezerPremium = deezerAccountPremium;
    deezerStatusError = null;
    return jsonEncode({
      'name': deezerAccountName,
      'offer': deezerAccountOffer,
      'premium': deezerAccountPremium,
    });
  }

  @override
  String deezerLogout() {
    deezerLogoutCalls++;
    deezerLoggedIn = false;
    deezerName = null;
    deezerOffer = null;
    deezerPremium = false;
    deezerStatusError = null;
    return buildStatusJson();
  }

  @override
  Future<String> qobuzLogin({
    required String email,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    qobuzLoginCalls.add({
      'email': email,
      'password': password,
      'mode': mode,
      'socksPort': socksPort,
    });
    if (qobuzLoginError != null) throw Exception(qobuzLoginError!);
    if (qobuzRawResponse != null) return qobuzRawResponse!;
    qobuzConfigured = true;
    qobuzEmail = email.trim();
    return jsonEncode({
      'token': _validQobuzToken,
      'email': email.trim(),
      'app_id': _validQobuzAppId,
      'app_secret': _validQobuzAppSecret,
    });
  }

  @override
  Future<String> qobuzLoginToken({
    required String token,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    qobuzTokenCalls.add({'token': token, 'mode': mode, 'socksPort': socksPort});
    if (qobuzTokenError != null) throw Exception(qobuzTokenError!);
    if (qobuzRawResponse != null) return qobuzRawResponse!;
    qobuzConfigured = true;
    if (qobuzEmail == null || qobuzEmail!.isEmpty) {
      qobuzEmail = qobuzTokenEmail;
    }
    return jsonEncode({
      'token': token,
      'email': qobuzEmail,
      'app_id': _validQobuzAppId,
      'app_secret': _validQobuzAppSecret,
    });
  }

  @override
  String qobuzLogout() {
    qobuzLogoutCalls++;
    qobuzConfigured = false;
    qobuzEmail = null;
    return buildStatusJson();
  }

  @override
  Future<List<rust.CanonicalTrack>> deezerFlowTracks({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    flowCalls.add({'limit': limit, 'mode': mode, 'socksPort': socksPort});
    return flowTracks;
  }

  @override
  Future<List<rust.CanonicalTrack>> catalogCharts({
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    chartsCalls.add({'mode': mode, 'socksPort': socksPort});
    return chartTracks;
  }
}

ProviderContainer _container({
  required _SourcesFakeBridge bridge,
  required FakeSecretStore secrets,
  FakeVpnSecretStore? vpnSecrets,
}) {
  final container = ProviderContainer(
    overrides: [
      coreBridgeProvider.overrideWithValue(bridge),
      secretStoreProvider.overrideWithValue(secrets),
      vpnSecretStoreProvider.overrideWithValue(
        vpnSecrets ?? FakeVpnSecretStore(),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

Widget _sectionApp() {
  return MaterialApp(
    theme: OmniTheme.dark(),
    home: const Scaffold(
      body: SingleChildScrollView(child: SourcesSettingsSection()),
    ),
  );
}

Future<void> _enter(WidgetTester tester, String key, String text) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.enterText(finder, text);
}

Future<void> _tap(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SourcesController', () {
    test('load reads stored secrets, configures core, restores Deezer session and parses status', () async {
      final bridge = _SourcesFakeBridge();
      final secrets = FakeSecretStore();
      secrets.values.addAll({
        SourceSecretKeys.qobuzToken: 'qt',
        SourceSecretKeys.qobuzEmail: _validQobuzEmail,
        SourceSecretKeys.qobuzAppId: _validQobuzAppId,
        SourceSecretKeys.qobuzAppSecret: _validQobuzAppSecret,
        SourceSecretKeys.monochromeSession: _validMonoSession,
        SourceSecretKeys.monochromeServers: '["https://relay1.example"]',
        SourceSecretKeys.deezerArl: '  arl-value  ',
      });
      final container = _container(bridge: bridge, secrets: secrets);
      final controller = container.read(sourcesControllerProvider.notifier);
      await controller.load();
      final state = container.read(sourcesControllerProvider);

      expect(bridge.configureCalls, hasLength(1));
      expect(bridge.configureCalls.single, {
        'qobuzToken': 'qt',
        'qobuzEmail': _validQobuzEmail,
        'qobuzAppId': _validQobuzAppId,
        'qobuzAppSecret': _validQobuzAppSecret,
        'monochromeSession': _validMonoSession,
        'monochromeServersJson': '["https://relay1.example"]',
        'deezerArl': 'arl-value',
      });
      expect(bridge.deezerLoginCalls, hasLength(1));
      expect(bridge.deezerLoginCalls.single['arl'], 'arl-value');
      expect(bridge.deezerLoginCalls.single['mode'], rust.VpnMode.directOnly);
      expect(bridge.deezerLoginCalls.single['socksPort'], isNull);

      expect(state.loaded, isTrue);
      expect(state.busy, isFalse);
      expect(state.error, isNull);
      expect(state.cascadeOrder, kDefaultCascadeOrder);
      expect(state.deezerLoggedIn, isTrue);
      expect(state.deezerName, 'Test User');
      expect(state.deezerOffer, 'PREMIUM');
      expect(state.deezerPremium, isTrue);
      expect(state.deezerError, isNull);
      expect(state.qobuzConfigured, isTrue);
      expect(state.qobuzEmail, 'q@example.com');
      expect(state.monochromeConfigured, isTrue);
      expect(state.monochromeSessionConfigured, isTrue);
      expect(state.monochromeServers, ['https://relay1.example']);
      expect(state.monochromeBaseUrl, 'https://mono.example.org');
      expect(state.jiosaavnEnabled, isTrue);
      expect(state.muzofondEnabled, isTrue);
      expect(state.audiusEnabled, isTrue);
      expect(state.relaysCount, 4);
      expect(state.previewEnabled, isTrue);
      expect(state.soundcloudEnabled, isTrue);
      expect(state.bandcampEnabled, isTrue);
      expect(state.rawStatus['relays'], isA<Map>());
    });

    test('ensureLoaded loads only once', () async {
      final bridge = _SourcesFakeBridge();
      final container = _container(bridge: bridge, secrets: FakeSecretStore());
      final controller = container.read(sourcesControllerProvider.notifier);
      await controller.ensureLoaded();
      await controller.ensureLoaded();
      expect(bridge.configureCalls, hasLength(1));
      expect(container.read(sourcesControllerProvider).loaded, isTrue);
    });

    test('load keeps running when Deezer session restore fails and reports deezerError', () async {
      final bridge = _SourcesFakeBridge()..deezerLoginError = 'ARL истёк';
      final secrets = FakeSecretStore();
      secrets.values[SourceSecretKeys.deezerArl] = 'stale-arl';
      secrets.values[SourceSecretKeys.qobuzToken] = 'qt';
      secrets.values[SourceSecretKeys.qobuzEmail] = _validQobuzEmail;
      secrets.values[SourceSecretKeys.qobuzAppId] = _validQobuzAppId;
      secrets.values[SourceSecretKeys.qobuzAppSecret] = _validQobuzAppSecret;
      final container = _container(bridge: bridge, secrets: secrets);
      final controller = container.read(sourcesControllerProvider.notifier);
      await controller.load();
      final state = container.read(sourcesControllerProvider);
      expect(state.loaded, isTrue);
      expect(state.busy, isFalse);
      expect(state.error, isNull);
      expect(state.deezerLoggedIn, isFalse);
      expect(state.deezerError, 'ARL истёк');
      expect(state.qobuzConfigured, isTrue);
      expect(state.qobuzEmail, 'q@example.com');
    });

    test(
      'load surfaces configure validation errors and marks loaded',
      () async {
        final bridge = _SourcesFakeBridge()
          ..configureError = 'Некорректный ARL';
        final container = _container(
          bridge: bridge,
          secrets: FakeSecretStore(),
        );
        final controller = container.read(sourcesControllerProvider.notifier);
        await controller.load();
        final state = container.read(sourcesControllerProvider);
        expect(state.loaded, isTrue);
        expect(state.busy, isFalse);
        expect(state.error, 'Настройка источников: Некорректный ARL');
        expect(bridge.deezerLoginCalls, isEmpty);
      },
    );

    test('load sanitizes poisoned stored secrets per source and still restores Deezer', () async {
      final bridge = _SourcesFakeBridge();
      final secrets = FakeSecretStore();
      secrets.values.addAll({
        SourceSecretKeys.qobuzToken: 'bad token with spaces',
        SourceSecretKeys.qobuzEmail: 'not-an-email',
        SourceSecretKeys.qobuzAppId: 'app',
        SourceSecretKeys.qobuzAppSecret: 'short',
        SourceSecretKeys.monochromeSession: 'bad-session',
        SourceSecretKeys.monochromeServers: '{"not":"a list"}',
        SourceSecretKeys.deezerArl: '  arl-ok  ',
      });
      final container = _container(bridge: bridge, secrets: secrets);
      final controller = container.read(sourcesControllerProvider.notifier);
      await controller.load();
      final state = container.read(sourcesControllerProvider);

      expect(bridge.configureCalls.single, {
        'qobuzToken': '',
        'qobuzEmail': '',
        'qobuzAppId': '',
        'qobuzAppSecret': '',
        'monochromeSession': '',
        'monochromeServersJson': '[]',
        'deezerArl': 'arl-ok',
      });
      expect(bridge.deezerLoginCalls.single['arl'], 'arl-ok');
      expect(state.deezerLoggedIn, isTrue);
      expect(state.qobuzConfigured, isFalse);
      expect(state.monochromeConfigured, isFalse);
      expect(state.monochromeSessionConfigured, isFalse);
      expect(state.monochromeServers, isEmpty);
      expect(state.error, contains('Qobuz: сохранённые данные повреждены'));
      expect(
        state.error,
        contains('Monochrome: сохранённая сессия повреждена'),
      );
      expect(
        state.error,
        contains('Monochrome: список relay-серверов повреждён'),
      );
    });

    test('load filters invalid Monochrome relay servers to unique http/https max 10', () async {
      final bridge = _SourcesFakeBridge();
      final secrets = FakeSecretStore();
      final rawServers = [
        'https://r1.example',
        'http://r2.example',
        'ftp://bad.example',
        'https://r1.example',
        '',
        'not a url',
        for (var i = 1; i <= 12; i++) 'https://r$i.example',
      ];
      secrets.values[SourceSecretKeys.monochromeServers] = jsonEncode(
        rawServers,
      );
      final container = _container(bridge: bridge, secrets: secrets);
      final controller = container.read(sourcesControllerProvider.notifier);
      await controller.load();
      final state = container.read(sourcesControllerProvider);
      final expected = [
        'https://r1.example',
        'http://r2.example',
        'https://r2.example',
        for (var i = 3; i <= 9; i++) 'https://r$i.example',
      ];
      final configured = bridge.configureCalls.single['monochromeServersJson']!;
      expect(jsonDecode(configured), expected);
      expect(state.monochromeServers, expected);
      expect(state.error, isNull);
    });

    test(
      'retries Deezer restore when VPN starts, keeps ARL across failures',
      () async {
        final bridge = _SourcesFakeBridge()..failDeezerWithoutProxy = true;
        final secrets = FakeSecretStore();
        secrets.values[SourceSecretKeys.deezerArl] = 'arl-retry';
        final vpnSecrets = FakeVpnSecretStore();
        final container = _container(
          bridge: bridge,
          secrets: secrets,
          vpnSecrets: vpnSecrets,
        );
        final controller = container.read(sourcesControllerProvider.notifier);
        await controller.load();
        var state = container.read(sourcesControllerProvider);
        expect(bridge.deezerLoginCalls, hasLength(1));
        expect(bridge.deezerLoginCalls.single['mode'], rust.VpnMode.directOnly);
        expect(state.deezerLoggedIn, isFalse);
        expect(state.deezerError, 'Deezer недоступен без VPN');

        // First VPN start: retry fails with a network error, ARL must be kept.
        bridge.deezerLoginError = 'Сеть недоступна';
        final vpn = container.read(vpnControllerProvider.notifier);
        await vpn.toggle();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        state = container.read(sourcesControllerProvider);
        expect(bridge.deezerLoginCalls, hasLength(2));
        expect(bridge.deezerLoginCalls.last['mode'], rust.VpnMode.auto);
        expect(bridge.deezerLoginCalls.last['socksPort'], 10808);
        expect(state.deezerLoggedIn, isFalse);
        expect(state.deezerError, 'Сеть недоступна');
        expect(secrets.values[SourceSecretKeys.deezerArl], 'arl-retry');

        // Second VPN start after clearing the error succeeds with the retained ARL.
        bridge.deezerLoginError = null;
        await vpn.toggle();
        await vpn.toggle();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        state = container.read(sourcesControllerProvider);
        expect(bridge.deezerLoginCalls, hasLength(3));
        expect(bridge.deezerLoginCalls.last['mode'], rust.VpnMode.auto);
        expect(bridge.deezerLoginCalls.last['socksPort'], 10808);
        expect(state.deezerLoggedIn, isTrue);
        expect(state.deezerError, isNull);
        expect(state.info, contains('Deezer: вход выполнен'));
      },
    );

    test(
      'loginDeezer validates input, persists ARL and refreshes status',
      () async {
        final bridge = _SourcesFakeBridge();
        final secrets = FakeSecretStore();
        final container = _container(bridge: bridge, secrets: secrets);
        final controller = container.read(sourcesControllerProvider.notifier);
        await controller.ensureLoaded();
        await controller.loginDeezer('  my-arl  ');
        var state = container.read(sourcesControllerProvider);
        expect(bridge.deezerLoginCalls.single['arl'], 'my-arl');
        expect(secrets.values[SourceSecretKeys.deezerArl], 'my-arl');
        expect(state.deezerLoggedIn, isTrue);
        expect(state.error, isNull);
        expect(state.busy, isFalse);
        expect(state.info, 'Deezer: вход выполнен (PREMIUM)');

        await controller.loginDeezer('   ');
        state = container.read(sourcesControllerProvider);
        expect(state.error, 'Введите ARL cookie');
        expect(bridge.deezerLoginCalls, hasLength(1));
      },
    );

    test('loginDeezer surfaces errors without persisting secret', () async {
      final bridge = _SourcesFakeBridge()
        ..deezerLoginError = 'Неверный ARL cookie';
      final secrets = FakeSecretStore();
      final container = _container(bridge: bridge, secrets: secrets);
      final controller = container.read(sourcesControllerProvider.notifier);
      await controller.ensureLoaded();
      await controller.loginDeezer('bad-arl');
      final state = container.read(sourcesControllerProvider);
      expect(state.error, 'Deezer: Неверный ARL cookie');
      expect(state.deezerLoggedIn, isFalse);
      expect(state.busy, isFalse);
      expect(state.info, isNull);
      expect(secrets.values.containsKey(SourceSecretKeys.deezerArl), isFalse);
    });

    test('logoutDeezer deletes ARL and clears session', () async {
      final bridge = _SourcesFakeBridge();
      final secrets = FakeSecretStore();
      secrets.values[SourceSecretKeys.deezerArl] = 'arl';
      final container = _container(bridge: bridge, secrets: secrets);
      final controller = container.read(sourcesControllerProvider.notifier);
      await controller.ensureLoaded();
      expect(container.read(sourcesControllerProvider).deezerLoggedIn, isTrue);
      await controller.logoutDeezer();
      final state = container.read(sourcesControllerProvider);
      expect(secrets.values.containsKey(SourceSecretKeys.deezerArl), isFalse);
      expect(bridge.deezerLogoutCalls, 1);
      expect(state.deezerLoggedIn, isFalse);
      expect(state.deezerName, isNull);
      expect(state.deezerOffer, isNull);
      expect(state.info, 'Deezer: выход выполнен');
      expect(state.error, isNull);
    });

    test('loginQobuz saves credentials, loginQobuzToken saves token, logoutQobuz deletes all keys', () async {
      final bridge = _SourcesFakeBridge();
      final secrets = FakeSecretStore();
      final container = _container(bridge: bridge, secrets: secrets);
      final controller = container.read(sourcesControllerProvider.notifier);
      await controller.ensureLoaded();

      await controller.loginQobuz(' user@example.com ', ' pass123 ');
      expect(bridge.qobuzLoginCalls.single, {
        'email': 'user@example.com',
        'password': ' pass123 ',
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
      expect(secrets.values[SourceSecretKeys.qobuzToken], _validQobuzToken);
      expect(secrets.values[SourceSecretKeys.qobuzEmail], 'user@example.com');
      expect(secrets.values[SourceSecretKeys.qobuzAppId], _validQobuzAppId);
      expect(
        secrets.values[SourceSecretKeys.qobuzAppSecret],
        _validQobuzAppSecret,
      );
      var state = container.read(sourcesControllerProvider);
      expect(state.qobuzConfigured, isTrue);
      expect(state.qobuzEmail, 'user@example.com');
      expect(state.info, 'Qobuz: вход выполнен');
      expect(state.error, isNull);

      // Password is passed verbatim (spaces preserved) and only empty is rejected.
      await controller.loginQobuz('user@example.com', '   ');
      expect(bridge.qobuzLoginCalls.last['password'], '   ');
      final callsAfterSpaces = bridge.qobuzLoginCalls.length;
      await controller.loginQobuz('user@example.com', '');
      expect(
        container.read(sourcesControllerProvider).error,
        'Введите email и пароль Qobuz',
      );
      expect(bridge.qobuzLoginCalls.length, callsAfterSpaces);

      await controller.logoutQobuz();
      expect(bridge.qobuzLogoutCalls, 1);
      for (final key in const [
        SourceSecretKeys.qobuzToken,
        SourceSecretKeys.qobuzEmail,
        SourceSecretKeys.qobuzAppId,
        SourceSecretKeys.qobuzAppSecret,
      ]) {
        expect(
          secrets.values.containsKey(key),
          isFalse,
          reason: 'key $key must be deleted',
        );
      }
      state = container.read(sourcesControllerProvider);
      expect(state.qobuzConfigured, isFalse);
      expect(state.qobuzEmail, isNull);
      expect(state.info, 'Qobuz: выход выполнен');

      await controller.loginQobuzToken('  tok-123  ');
      expect(bridge.qobuzTokenCalls.single['token'], 'tok-123');
      expect(secrets.values[SourceSecretKeys.qobuzToken], 'tok-123');
      expect(secrets.values[SourceSecretKeys.qobuzEmail], 'user@example.com');
      expect(secrets.values[SourceSecretKeys.qobuzAppId], _validQobuzAppId);
      expect(
        secrets.values[SourceSecretKeys.qobuzAppSecret],
        _validQobuzAppSecret,
      );
      state = container.read(sourcesControllerProvider);
      expect(state.qobuzConfigured, isTrue);
      expect(state.info, 'Qobuz: вход по токену выполнен');
    });

    test(
      'qobuz validation errors, bridge errors and malformed creds surface',
      () async {
        final bridge = _SourcesFakeBridge();
        final secrets = FakeSecretStore();
        final container = _container(bridge: bridge, secrets: secrets);
        final controller = container.read(sourcesControllerProvider.notifier);
        await controller.ensureLoaded();

        await controller.loginQobuz('', 'pass');
        expect(
          container.read(sourcesControllerProvider).error,
          'Введите email и пароль Qobuz',
        );
        await controller.loginQobuzToken('   ');
        expect(
          container.read(sourcesControllerProvider).error,
          'Введите токен Qobuz',
        );
        expect(bridge.qobuzLoginCalls, isEmpty);
        expect(bridge.qobuzTokenCalls, isEmpty);

        bridge.qobuzLoginError = 'Неверный пароль';
        await controller.loginQobuz('user@example.com', 'bad');
        expect(
          container.read(sourcesControllerProvider).error,
          'Qobuz: Неверный пароль',
        );
        expect(
          secrets.values.containsKey(SourceSecretKeys.qobuzToken),
          isFalse,
        );

        bridge.qobuzLoginError = null;
        bridge.qobuzTokenError = 'Токен истёк';
        await controller.loginQobuzToken('bad-token');
        expect(
          container.read(sourcesControllerProvider).error,
          'Qobuz: Токен истёк',
        );
        expect(
          secrets.values.containsKey(SourceSecretKeys.qobuzToken),
          isFalse,
        );

        bridge.qobuzTokenError = null;
        bridge.qobuzRawResponse = '{}';
        await controller.loginQobuzToken('tok');
        expect(
          container.read(sourcesControllerProvider).error,
          'Qobuz: Qobuz не вернул токен',
        );
        expect(
          secrets.values.containsKey(SourceSecretKeys.qobuzToken),
          isFalse,
        );
        expect(container.read(sourcesControllerProvider).busy, isFalse);
      },
    );

    test('saveMonochrome dedupes servers, preserves other creds and persists only on success', () async {
      final bridge = _SourcesFakeBridge();
      final secrets = FakeSecretStore();
      secrets.values.addAll({
        SourceSecretKeys.qobuzToken: 'qt',
        SourceSecretKeys.qobuzEmail: _validQobuzEmail,
        SourceSecretKeys.qobuzAppId: _validQobuzAppId,
        SourceSecretKeys.qobuzAppSecret: _validQobuzAppSecret,
        SourceSecretKeys.deezerArl: 'arl-1',
        SourceSecretKeys.monochromeSession: _validMonoSession,
        SourceSecretKeys.monochromeServers: '["https://old.example"]',
      });
      final container = _container(
        bridge: bridge,
        secrets: secrets,
        vpnSecrets: FakeVpnSecretStore(),
      );
      final controller = container.read(sourcesControllerProvider.notifier);
      await controller.ensureLoaded();
      await controller.saveMonochrome(
        session: '  $_validMonoSession  ',
        serversText:
            'https://r1.example\nhttps://r2.example, https://r1.example\n\n',
      );
      final call = bridge.configureCalls.last;
      expect(call['monochromeSession'], _validMonoSession);
      expect(
        call['monochromeServersJson'],
        '["https://r1.example","https://r2.example"]',
      );
      expect(call['qobuzToken'], 'qt');
      expect(call['qobuzEmail'], _validQobuzEmail);
      expect(call['qobuzAppId'], _validQobuzAppId);
      expect(call['qobuzAppSecret'], _validQobuzAppSecret);
      expect(call['deezerArl'], 'arl-1');
      expect(
        secrets.values[SourceSecretKeys.monochromeSession],
        _validMonoSession,
      );
      expect(
        secrets.values[SourceSecretKeys.monochromeServers],
        '["https://r1.example","https://r2.example"]',
      );
      final state = container.read(sourcesControllerProvider);
      expect(state.monochromeSessionConfigured, isTrue);
      expect(state.monochromeServers, [
        'https://r1.example',
        'https://r2.example',
      ]);
      expect(state.info, 'Monochrome: настройки сохранены');
      expect(state.error, isNull);
    });

    test(
      'saveMonochrome surfaces validation error and does not persist',
      () async {
        final bridge = _SourcesFakeBridge();
        final secrets = FakeSecretStore();
        secrets.values[SourceSecretKeys.monochromeSession] = _validMonoSession;
        secrets.values[SourceSecretKeys.monochromeServers] =
            '["https://keep.example"]';
        final container = _container(bridge: bridge, secrets: secrets);
        final controller = container.read(sourcesControllerProvider.notifier);
        await controller.ensureLoaded();

        bridge.configureError = 'Relay URL должен начинаться с https://';
        await controller.saveMonochrome(
          session: 'new-session',
          serversText: 'ftp://bad.example',
        );
        final state = container.read(sourcesControllerProvider);
        expect(
          state.error,
          'Monochrome: Relay URL должен начинаться с https://',
        );
        expect(state.busy, isFalse);
        expect(
          secrets.values[SourceSecretKeys.monochromeSession],
          _validMonoSession,
        );
        expect(
          secrets.values[SourceSecretKeys.monochromeServers],
          '["https://keep.example"]',
        );
      },
    );

    test('saveMonochrome with empty session deletes stored session', () async {
      final bridge = _SourcesFakeBridge();
      final secrets = FakeSecretStore();
      secrets.values[SourceSecretKeys.monochromeSession] = _validMonoSession;
      secrets.values[SourceSecretKeys.monochromeServers] =
          '["https://old.example"]';
      final container = _container(bridge: bridge, secrets: secrets);
      final controller = container.read(sourcesControllerProvider.notifier);
      await controller.ensureLoaded();
      expect(
        container.read(sourcesControllerProvider).monochromeSessionConfigured,
        isTrue,
      );
      await controller.saveMonochrome(
        session: '   ',
        serversText: 'https://r1.example',
      );
      expect(
        secrets.values.containsKey(SourceSecretKeys.monochromeSession),
        isFalse,
      );
      expect(
        secrets.values[SourceSecretKeys.monochromeServers],
        '["https://r1.example"]',
      );
      final state = container.read(sourcesControllerProvider);
      expect(state.monochromeSessionConfigured, isFalse);
      expect(state.monochromeServers, ['https://r1.example']);
    });

    test(
      'loadFlowTracks requires login, then passes route and limit',
      () async {
        final bridge = _SourcesFakeBridge();
        final container = _container(
          bridge: bridge,
          secrets: FakeSecretStore(),
        );
        final controller = container.read(sourcesControllerProvider.notifier);
        await expectLater(
          controller.loadFlowTracks(),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              'Deezer: войдите в аккаунт в настройках источников',
            ),
          ),
        );
        expect(bridge.statusCalls, 1);
        expect(bridge.flowCalls, isEmpty);

        final loggedInBridge = _SourcesFakeBridge()
          ..deezerLoggedIn = true
          ..flowTracks = [
            _catalogTrack('flow-1', 'Flow One'),
            _catalogTrack('flow-2', 'Flow Two'),
          ];
        final loggedInContainer = _container(
          bridge: loggedInBridge,
          secrets: FakeSecretStore(),
          vpnSecrets: FakeVpnSecretStore(),
        );
        final vpn = loggedInContainer.read(vpnControllerProvider.notifier);
        await vpn.toggle();
        expect(loggedInContainer.read(vpnControllerProvider).isRunning, isTrue);
        final loggedInController = loggedInContainer.read(
          sourcesControllerProvider.notifier,
        );
        await loggedInController.ensureLoaded();
        final tracks = await loggedInController.loadFlowTracks(limit: 10);
        expect(tracks.map((t) => t.id).toList(), ['flow-1', 'flow-2']);
        expect(loggedInBridge.flowCalls.single, {
          'limit': 10,
          'mode': rust.VpnMode.auto,
          'socksPort': 10808,
        });
      },
    );

    test('loadCharts passes route and returns chart tracks', () async {
      final bridge = _SourcesFakeBridge()
        ..chartTracks = [_catalogTrack('chart-1', 'Chart One')];
      final container = _container(bridge: bridge, secrets: FakeSecretStore());
      final controller = container.read(sourcesControllerProvider.notifier);
      final tracks = await controller.loadCharts();
      expect(tracks.single.id, 'chart-1');
      expect(bridge.chartsCalls.single, {
        'mode': rust.VpnMode.directOnly,
        'socksPort': null,
      });
    });
  });

  group('SourcesSettingsSection', () {
    testWidgets(
      'renders cascade chips, keyless statuses and logged-in statuses',
      (tester) async {
        final bridge = _SourcesFakeBridge();
        final h = (await tester.runAsync(() => _createHarness(bridge)))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        h.secrets.secrets.values.addAll({
          SourceSecretKeys.deezerArl: 'arl-test',
          SourceSecretKeys.qobuzToken: 'qt',
          SourceSecretKeys.qobuzEmail: _validQobuzEmail,
          SourceSecretKeys.qobuzAppId: _validQobuzAppId,
          SourceSecretKeys.qobuzAppSecret: _validQobuzAppSecret,
          SourceSecretKeys.monochromeSession: _validMonoSession,
          SourceSecretKeys.monochromeServers: '["https://r1.example"]',
        });
        await tester.pumpWidget(
          ProviderScope(overrides: h.overrides(), child: _sectionApp()),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('sources-cascade')), findsOneWidget);
        for (final id in kDefaultCascadeOrder) {
          expect(
            find.byKey(ValueKey('sources-cascade-$id')),
            findsOneWidget,
            reason: 'cascade chip $id must be present',
          );
        }
        for (final label in const [
          'Lossless-релеи',
          'Deezer (полный)',
          'Qobuz FLAC',
          'Monochrome FLAC',
          'YouTube Music',
          'YouTube видео',
          'SoundCloud',
          'Bandcamp',
          'JioSaavn',
          'Muzofond',
          'Audius',
          'Превью 30 с',
        ]) {
          expect(find.text(label), findsOneWidget, reason: label);
        }
        expect(
          find.byKey(const ValueKey('sources-keyless-status')),
          findsOneWidget,
        );
        expect(find.textContaining('полные треки без ключа'), findsNWidgets(3));
        expect(find.textContaining('Lossless-релеи: 4'), findsOneWidget);

        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('sources-deezer-status')))
              .data,
          'Вход выполнен: Test User · PREMIUM · FLAC',
        );
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('sources-qobuz-status')))
              .data,
          'Подключён: q@example.com',
        );
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('sources-monochrome-status')),
              )
              .data,
          'Сессия задана · 1 relay-серверов',
        );
        expect(
          tester
              .widget<TextField>(
                find.byKey(const ValueKey('sources-qobuz-email')),
              )
              .controller!
              .text,
          'q@example.com',
        );
        expect(
          tester
              .widget<TextField>(
                find.byKey(const ValueKey('sources-monochrome-servers')),
              )
              .controller!
              .text,
          'https://r1.example',
        );
      },
    );

    testWidgets(
      'Deezer login sends ARL, clears field and logout resets status',
      (tester) async {
        final bridge = _SourcesFakeBridge();
        final h = (await tester.runAsync(() => _createHarness(bridge)))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        await tester.pumpWidget(
          ProviderScope(overrides: h.overrides(), child: _sectionApp()),
        );
        await tester.pumpAndSettle();

        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('sources-deezer-status')))
              .data,
          'Не подключён — полные треки Deezer недоступны',
        );
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const ValueKey('sources-deezer-logout')),
              )
              .onPressed,
          isNull,
        );

        await _enter(tester, 'sources-deezer-arl', 'new-arl');
        await _tap(tester, 'sources-deezer-login');

        expect(bridge.deezerLoginCalls.single['arl'], 'new-arl');
        expect(h.secrets.secrets.values[SourceSecretKeys.deezerArl], 'new-arl');
        expect(
          tester
              .widget<TextField>(
                find.byKey(const ValueKey('sources-deezer-arl')),
              )
              .controller!
              .text,
          isEmpty,
        );
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('sources-deezer-status')))
              .data,
          'Вход выполнен: Test User · PREMIUM · FLAC',
        );
        expect(find.byKey(const ValueKey('sources-info')), findsOneWidget);
        expect(find.textContaining('Deezer: вход выполнен'), findsOneWidget);
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const ValueKey('sources-deezer-logout')),
              )
              .onPressed,
          isNotNull,
        );

        await _tap(tester, 'sources-deezer-logout');
        expect(bridge.deezerLogoutCalls, 1);
        expect(
          h.secrets.secrets.values.containsKey(SourceSecretKeys.deezerArl),
          isFalse,
        );
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('sources-deezer-status')))
              .data,
          'Не подключён — полные треки Deezer недоступны',
        );
      },
    );

    testWidgets('Qobuz login saves credentials and updates status', (
      tester,
    ) async {
      final bridge = _SourcesFakeBridge();
      final h = (await tester.runAsync(() => _createHarness(bridge)))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      await tester.pumpWidget(
        ProviderScope(overrides: h.overrides(), child: _sectionApp()),
      );
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('sources-qobuz-status')))
            .data,
        'Не подключён',
      );
      await _enter(tester, 'sources-qobuz-email', 'user@example.com');
      await _enter(tester, 'sources-qobuz-password', 'pass123');
      await _tap(tester, 'sources-qobuz-login');

      expect(bridge.qobuzLoginCalls.single['email'], 'user@example.com');
      expect(bridge.qobuzLoginCalls.single['password'], 'pass123');
      expect(
        h.secrets.secrets.values[SourceSecretKeys.qobuzToken],
        _validQobuzToken,
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('sources-qobuz-status')))
            .data,
        'Подключён: user@example.com',
      );
      expect(find.textContaining('Qobuz: вход выполнен'), findsOneWidget);

      await _enter(tester, 'sources-qobuz-token', 'tok-999');
      await _tap(tester, 'sources-qobuz-token-login');
      expect(bridge.qobuzTokenCalls.single['token'], 'tok-999');
      expect(h.secrets.secrets.values[SourceSecretKeys.qobuzToken], 'tok-999');
      expect(
        find.textContaining('Qobuz: вход по токену выполнен'),
        findsOneWidget,
      );
    });

    testWidgets('Monochrome save sends parsed servers and persists session', (
      tester,
    ) async {
      final bridge = _SourcesFakeBridge();
      final h = (await tester.runAsync(() => _createHarness(bridge)))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      await tester.pumpWidget(
        ProviderScope(overrides: h.overrides(), child: _sectionApp()),
      );
      await tester.pumpAndSettle();

      await _enter(tester, 'sources-monochrome-session', _validMonoSession);
      await _enter(
        tester,
        'sources-monochrome-servers',
        'https://r1.example\nhttps://r2.example, https://r1.example',
      );
      await _tap(tester, 'sources-monochrome-save');

      final call = bridge.configureCalls.last;
      expect(call['monochromeSession'], _validMonoSession);
      expect(
        call['monochromeServersJson'],
        '["https://r1.example","https://r2.example"]',
      );
      expect(
        h.secrets.secrets.values[SourceSecretKeys.monochromeSession],
        _validMonoSession,
      );
      expect(
        h.secrets.secrets.values[SourceSecretKeys.monochromeServers],
        '["https://r1.example","https://r2.example"]',
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('sources-monochrome-status')),
            )
            .data,
        'Сессия задана · 2 relay-серверов',
      );
      expect(
        find.textContaining('Monochrome: настройки сохранены'),
        findsOneWidget,
      );
    });

    testWidgets(
      'error banner is shown on configure failure and Monochrome error',
      (tester) async {
        final bridge = _SourcesFakeBridge()
          ..configureError = 'Некорректный relay URL';
        final h = (await tester.runAsync(() => _createHarness(bridge)))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        await tester.pumpWidget(
          ProviderScope(overrides: h.overrides(), child: _sectionApp()),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('sources-error')), findsOneWidget);
        expect(find.textContaining('Некорректный relay URL'), findsOneWidget);

        bridge.configureError = null;
        await _tap(tester, 'sources-refresh');
        expect(find.byKey(const ValueKey('sources-error')), findsNothing);

        bridge.configureError = 'Relay URL должен начинаться с https://';
        await _enter(tester, 'sources-monochrome-session', 'sess');
        await _enter(tester, 'sources-monochrome-servers', 'ftp://bad.example');
        await _tap(tester, 'sources-monochrome-save');
        expect(find.byKey(const ValueKey('sources-error')), findsOneWidget);
        expect(
          find.textContaining('Relay URL должен начинаться с https://'),
          findsOneWidget,
        );
        expect(
          h.secrets.secrets.values.containsKey(
            SourceSecretKeys.monochromeSession,
          ),
          isFalse,
        );
      },
    );

    testWidgets('loading state disables all action buttons', (tester) async {
      final bridge = _SourcesFakeBridge()..configureGate = Completer<void>();
      final h = (await tester.runAsync(() => _createHarness(bridge)))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      await tester.pumpWidget(
        ProviderScope(overrides: h.overrides(), child: _sectionApp()),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();

      for (final key in const [
        'sources-deezer-login',
        'sources-qobuz-login',
        'sources-qobuz-token-login',
        'sources-monochrome-save',
      ]) {
        expect(
          tester.widget<ButtonStyleButton>(find.byKey(ValueKey(key))).onPressed,
          isNull,
          reason: '$key must be disabled while loading',
        );
      }
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const ValueKey('sources-refresh')),
            )
            .onPressed,
        isNull,
      );

      bridge.configureGate!.complete();
      await tester.pumpAndSettle();
      for (final key in const [
        'sources-deezer-login',
        'sources-qobuz-login',
        'sources-qobuz-token-login',
        'sources-monochrome-save',
      ]) {
        expect(
          tester.widget<ButtonStyleButton>(find.byKey(ValueKey(key))).onPressed,
          isNotNull,
          reason: '$key must be enabled after loading',
        );
      }
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const ValueKey('sources-refresh')),
            )
            .onPressed,
        isNotNull,
      );
    });
  });
}
