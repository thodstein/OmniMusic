import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/theme.dart';
import 'package:omnimusic/features/extensions/extensions_controller.dart';
import 'package:omnimusic/features/extensions/extensions_page.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';
import 'support/harness.dart';

Map<String, dynamic> _pluginJson(
  String id, {
  String? name,
  bool enabled = true,
  String version = '1.0.0',
  List<String> capabilities = const ['lyrics.fetch'],
  String signedBy = 'publisher',
}) {
  return {
    'id': id,
    'name': name ?? id,
    'version': version,
    'capabilities': capabilities,
    'enabled': enabled,
    'signed_by': signedBy,
    'installed_at_ms': 1700000000000,
    'path': 'C:\\OmniMusic\\plugins\\$id',
  };
}

PlayerQueueItem _queueItem(
  String id, {
  required String title,
  String artist = 'Daft Punk',
  String album = 'Homework',
  int durationSeconds = 180,
}) {
  return PlayerQueueItem(
    id: id,
    title: title,
    artists: [artist],
    album: album,
    duration: Duration(seconds: durationSeconds),
    kind: PlaybackKind.local,
    localPath: 'C:\\Music\\$id.flac',
    sourceBadge: 'Локально',
    context: 'library',
  );
}

class ExtensionsBridge extends FakeCoreBridge {
  // ---- Plugins ---------------------------------------------------------------------------
  final List<String> pluginsDataDirs = [];
  final List<String> pluginsTrustedKeysPayloads = [];
  final List<rust.VpnMode> pluginsModes = [];
  final List<int?> pluginsSocksPorts = [];
  final List<Map<String, dynamic>> pluginFixtures = [];
  final List<({String id, bool enabled})> pluginEnabledCalls = [];
  final List<String> pluginRemoved = [];
  final List<String> installDirPaths = [];
  final List<({String indexUrl, String pluginId})> repositoryInstallCalls = [];
  Object? repositoryInstallError;

  @override
  void pluginsConfigure({
    required String dataDir,
    required String trustedKeysJson,
    required rust.VpnMode mode,
    int? socksPort,
  }) {
    pluginsDataDirs.add(dataDir);
    pluginsTrustedKeysPayloads.add(trustedKeysJson);
    pluginsModes.add(mode);
    pluginsSocksPorts.add(socksPort);
  }

  @override
  String pluginsList() => jsonEncode(pluginFixtures);

  @override
  String pluginsInstallDir({required String path}) {
    installDirPaths.add(path);
    final installed = _pluginJson('dir-plugin', name: 'Dir Plugin');
    pluginFixtures.add(installed);
    return jsonEncode(installed);
  }

  @override
  Future<String> pluginsInstallRepository({
    required String indexUrl,
    required String pluginId,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    repositoryInstallCalls.add((indexUrl: indexUrl, pluginId: pluginId));
    if (repositoryInstallError != null) throw repositoryInstallError!;
    final installed = _pluginJson(
      pluginId,
      name: 'Repo Plugin',
      version: '2.0.0',
    );
    pluginFixtures.add(installed);
    return jsonEncode(installed);
  }

  @override
  String pluginsSetEnabled({required String id, required bool enabled}) {
    pluginEnabledCalls.add((id: id, enabled: enabled));
    final index = pluginFixtures.indexWhere((plugin) => plugin['id'] == id);
    if (index < 0) throw StateError('plugin not found: $id');
    final updated = Map<String, dynamic>.of(pluginFixtures[index])
      ..['enabled'] = enabled;
    pluginFixtures[index] = updated;
    return jsonEncode(updated);
  }

  @override
  void pluginsRemove({required String id}) {
    pluginRemoved.add(id);
    pluginFixtures.removeWhere((plugin) => plugin['id'] == id);
  }

  // ---- Cast / DLNA -----------------------------------------------------------------------
  String castDiscoverJson = '[]';
  int castDiscoverCalls = 0;
  int? castDiscoverTimeoutMs;
  String castDescriptionJson = '{}';
  String? castDescriptionLocation;
  String castMediaServerStartJson = '{"port":0,"token":"","base_url":""}';
  int castMediaServerStartCalls = 0;
  int? castMediaServerStartPort;
  String castAddFileResult = '';
  String castAddProxyResult = '';
  final List<({String name, String path})> castAddFileCalls = [];
  final List<({String name, String url})> castAddProxyCalls = [];
  int castMediaServerStopCalls = 0;
  bool castMediaServerStopResult = true;
  final List<({String locationUrl, String action, String argsJson})>
  castControlCalls = [];
  final Map<String, String> castControlResponses = {};

  @override
  Future<String> castDiscover({int timeoutMs = 3000}) async {
    castDiscoverCalls++;
    castDiscoverTimeoutMs = timeoutMs;
    return castDiscoverJson;
  }

  @override
  Future<String> castDeviceInfo({required String locationUrl}) async {
    castDescriptionLocation = locationUrl;
    return castDescriptionJson;
  }

  @override
  Future<String> castMediaServerStart({int port = 0}) async {
    castMediaServerStartCalls++;
    castMediaServerStartPort = port;
    return castMediaServerStartJson;
  }

  @override
  Future<String> castMediaServerAddFile({
    required String name,
    required String path,
  }) async {
    castAddFileCalls.add((name: name, path: path));
    return castAddFileResult;
  }

  @override
  Future<String> castMediaServerAddProxy({
    required String name,
    required String url,
  }) async {
    castAddProxyCalls.add((name: name, url: url));
    return castAddProxyResult;
  }

  @override
  Future<bool> castMediaServerStop() async {
    castMediaServerStopCalls++;
    return castMediaServerStopResult;
  }

  @override
  Future<String> castControl({
    required String locationUrl,
    required String action,
    String argsJson = '{}',
  }) async {
    castControlCalls.add((
      locationUrl: locationUrl,
      action: action,
      argsJson: argsJson,
    ));
    return castControlResponses[action] ?? '{"ok":true}';
  }

  // ---- Discord ---------------------------------------------------------------------------
  bool discordAvailableValue = false;
  final List<({String clientId, bool enabled})> discordConfigureCalls = [];
  final List<Map<String, Object?>> discordUpdateCalls = [];
  int discordClearCalls = 0;
  int discordShutdownCalls = 0;

  @override
  bool discordAvailable() => discordAvailableValue;

  @override
  Future<void> discordConfigure({
    required String clientId,
    required bool enabled,
  }) async {
    discordConfigureCalls.add((clientId: clientId, enabled: enabled));
  }

  @override
  Future<void> discordUpdatePlayback({
    required String title,
    required String artist,
    required String album,
    required int positionMs,
    required int durationMs,
    String? artUrl,
    required bool paused,
  }) async {
    discordUpdateCalls.add({
      'title': title,
      'artist': artist,
      'album': album,
      'positionMs': positionMs,
      'durationMs': durationMs,
      'artUrl': artUrl,
      'paused': paused,
    });
  }

  @override
  Future<void> discordClearActivity() async {
    discordClearCalls++;
  }

  @override
  Future<void> discordShutdown() async {
    discordShutdownCalls++;
  }

  // ---- MPD -------------------------------------------------------------------------------
  bool mpdRunningValue = false;
  int mpdBoundPortValue = 0;
  String mpdStartJson = '{"port":6600}';
  final List<int> mpdStartPorts = [];
  int mpdStopCalls = 0;
  final List<String> mpdStateJsonCalls = [];
  List<String> mpdPollBatches = [];
  int mpdPollCalls = 0;

  @override
  Future<String> mpdStart({int port = 6600}) async {
    mpdStartPorts.add(port);
    final decoded = jsonDecode(mpdStartJson) as Map<String, dynamic>;
    final bound = (decoded['port'] as num?)?.toInt() ?? port;
    mpdRunningValue = true;
    mpdBoundPortValue = bound;
    return jsonEncode({'port': bound});
  }

  @override
  bool mpdStop() {
    mpdStopCalls++;
    mpdRunningValue = false;
    mpdBoundPortValue = 0;
    return true;
  }

  @override
  String mpdStatusJson() =>
      jsonEncode({'running': mpdRunningValue, 'port': mpdBoundPortValue});

  @override
  Future<void> mpdUpdateState({required String stateJson}) async {
    mpdStateJsonCalls.add(stateJson);
  }

  @override
  String mpdPollCommands() {
    mpdPollCalls++;
    if (mpdPollBatches.isEmpty) return '[]';
    return mpdPollBatches.removeAt(0);
  }
}

Future<(Harness, ExtensionsBridge)> _createExtensionsHarness() async {
  final base = await createHarness();
  final bridge = ExtensionsBridge();
  final harness = Harness(
    bridge: bridge,
    engine: base.engine,
    secrets: base.secrets,
    db: base.db,
    tempDir: base.tempDir,
    radio: base.radio,
    platform: base.platform,
  );
  return (harness, bridge);
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Условие не выполнилось за $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('plugins: configure, list, toggle, remove, repository install and trusted keys', () async {
    final (h, bridge) = await _createExtensionsHarness();
    addTearDown(h.dispose);
    final container = ProviderContainer(overrides: h.overrides());
    addTearDown(container.dispose);
    bridge.pluginFixtures.add(_pluginJson('lyrics-lrc', name: 'LRCLIB Bridge'));

    final pluginsDir = Directory(p.join(h.tempDir.path, 'plugins'));
    expect(pluginsDir.existsSync(), isFalse);
    final notifier = container.read(extensionsControllerProvider.notifier);
    await notifier.initialize();

    expect(pluginsDir.existsSync(), isTrue);
    expect(bridge.pluginsDataDirs.single, pluginsDir.path);
    expect(bridge.pluginsModes.single, rust.VpnMode.directOnly);
    expect(bridge.pluginsSocksPorts.single, isNull);
    expect(jsonDecode(bridge.pluginsTrustedKeysPayloads.single), isEmpty);
    var ext = container.read(extensionsControllerProvider);
    expect(ext.plugins.items.single.name, 'LRCLIB Bridge');
    expect(ext.plugins.items.single.enabled, isTrue);
    expect(ext.plugins.error, isNull);

    // Trusted key validation: slug-like id and 64 hex characters.
    final configCallsBefore = bridge.pluginsDataDirs.length;
    expect(
      await notifier.addTrustedKey(id: 'Bad Key!', publicKeyHex: 'ab' * 32),
      isFalse,
    );
    expect(
      container.read(extensionsControllerProvider).plugins.error,
      contains('ID ключа'),
    );
    expect(bridge.pluginsDataDirs.length, configCallsBefore);
    expect(
      await notifier.addTrustedKey(id: 'publisher', publicKeyHex: 'xyz'),
      isFalse,
    );
    expect(
      container.read(extensionsControllerProvider).plugins.error,
      contains('64 hex'),
    );
    expect(bridge.pluginsDataDirs.length, configCallsBefore);

    expect(
      await notifier.addTrustedKey(id: 'publisher', publicKeyHex: 'AB' * 32),
      isTrue,
    );
    final keyFile = File(p.join(pluginsDir.path, 'trusted_keys.json'));
    expect(keyFile.existsSync(), isTrue);
    final keysJson = jsonDecode(keyFile.readAsStringSync()) as List;
    expect(keysJson.single, {'id': 'publisher', 'public_key_hex': 'ab' * 32});
    expect(bridge.pluginsDataDirs.length, configCallsBefore + 1);
    expect(
      (jsonDecode(bridge.pluginsTrustedKeysPayloads.last) as List).single,
      {'id': 'publisher', 'public_key_hex': 'ab' * 32},
    );
    ext = container.read(extensionsControllerProvider);
    expect(ext.plugins.trustedKeys.single.id, 'publisher');
    expect(ext.plugins.info, contains('добавлен'));

    expect(
      await notifier.addTrustedKey(id: 'publisher', publicKeyHex: 'cd' * 32),
      isFalse,
    );
    expect(
      container.read(extensionsControllerProvider).plugins.error,
      contains('уже добавлен'),
    );
    expect(await notifier.removeTrustedKey('publisher'), isTrue);
    expect(jsonDecode(keyFile.readAsStringSync()), isEmpty);
    expect(
      container.read(extensionsControllerProvider).plugins.trustedKeys,
      isEmpty,
    );
    expect(await notifier.removeTrustedKey('missing'), isFalse);

    // Enable/disable switch.
    await notifier.setPluginEnabled('lyrics-lrc', false);
    expect(bridge.pluginEnabledCalls.single, (
      id: 'lyrics-lrc',
      enabled: false,
    ));
    ext = container.read(extensionsControllerProvider);
    expect(ext.plugins.items.single.enabled, isFalse);
    expect(ext.plugins.info, contains('выключен'));

    // Install from a local directory.
    await notifier.installPluginFromDirectory(r'C:\plugins\demo');
    expect(bridge.installDirPaths.single, r'C:\plugins\demo');
    expect(
      container
          .read(extensionsControllerProvider)
          .plugins
          .items
          .any((plugin) => plugin.id == 'dir-plugin'),
      isTrue,
    );

    // Repository validation + install.
    await notifier.installPluginFromRepository(
      indexUrl: 'ftp://plugins.example.org/index.json',
      pluginId: 'repo-plugin',
    );
    expect(bridge.repositoryInstallCalls, isEmpty);
    expect(
      container.read(extensionsControllerProvider).plugins.error,
      contains('http'),
    );
    await notifier.installPluginFromRepository(
      indexUrl: 'https://plugins.example.org/index.json',
      pluginId: 'Bad Slug!',
    );
    expect(bridge.repositoryInstallCalls, isEmpty);
    expect(
      container.read(extensionsControllerProvider).plugins.error,
      contains('ID плагина'),
    );
    await notifier.installPluginFromRepository(
      indexUrl: 'https://plugins.example.org/index.json',
      pluginId: 'repo-plugin',
    );
    expect(bridge.repositoryInstallCalls.single, (
      indexUrl: 'https://plugins.example.org/index.json',
      pluginId: 'repo-plugin',
    ));
    ext = container.read(extensionsControllerProvider);
    expect(
      ext.plugins.items.any((plugin) => plugin.id == 'repo-plugin'),
      isTrue,
    );
    expect(ext.plugins.info, contains('установлен из репозитория'));

    bridge.repositoryInstallError = Exception('signature mismatch');
    await notifier.installPluginFromRepository(
      indexUrl: 'https://plugins.example.org/index.json',
      pluginId: 'broken-plugin',
    );
    ext = container.read(extensionsControllerProvider);
    expect(ext.plugins.error, contains('signature mismatch'));
    expect(ext.plugins.error, contains('Установка из репозитория'));

    // Remove plugin.
    await notifier.removePlugin('lyrics-lrc');
    expect(bridge.pluginRemoved, ['lyrics-lrc']);
    ext = container.read(extensionsControllerProvider);
    expect(
      ext.plugins.items.any((plugin) => plugin.id == 'lyrics-lrc'),
      isFalse,
    );
    expect(ext.plugins.info, contains('удалён'));
  });

  test(
    'cast: discover, select, server, add proxy and set_uri+play ordering',
    () async {
      final (h, bridge) = await _createExtensionsHarness();
      addTearDown(h.dispose);
      final container = ProviderContainer(overrides: h.overrides());
      addTearDown(container.dispose);

      bridge.castDiscoverJson = jsonEncode([
        {
          'usn': 'uuid:tv-1::urn:schemas-upnp-org:device:MediaRenderer:1',
          'st': 'urn:schemas-upnp-org:device:MediaRenderer:1',
          'location': 'http://192.168.1.20:1900/desc.xml',
          'cache_control': 'max-age=1800',
          'server': 'Linux UPnP/1.0',
          'address': '192.168.1.20:1900',
        },
      ]);
      bridge.castDescriptionJson = jsonEncode({
        'location': 'http://192.168.1.20:1900/desc.xml',
        'friendly_name': 'Living Room TV',
        'manufacturer': 'Example Corp',
        'model_name': 'MediaRenderer 1',
        'udn': 'uuid:tv-1',
        'device_type': 'urn:schemas-upnp-org:device:MediaRenderer:1',
        'services': const [],
      });
      bridge.castMediaServerStartJson = jsonEncode({
        'port': 45678,
        'token': 'secret-token',
        'base_url': 'http://192.168.1.5:45678/secret-token',
      });
      bridge.castAddFileResult =
          'http://192.168.1.5:45678/secret-token/track.flac';
      bridge.castAddProxyResult = 'http://192.168.1.5:45678/secret-token/radio';

      final notifier = container.read(extensionsControllerProvider.notifier);
      await notifier.initialize();

      await notifier.discoverCastDevices(timeoutMs: 3000);
      expect(bridge.castDiscoverCalls, 1);
      expect(bridge.castDiscoverTimeoutMs, 3000);
      var cast = container.read(extensionsControllerProvider).cast;
      expect(
        cast.devices.single.usn,
        'uuid:tv-1::urn:schemas-upnp-org:device:MediaRenderer:1',
      );
      expect(cast.devices.single.location, 'http://192.168.1.20:1900/desc.xml');
      expect(cast.devices.single.address, '192.168.1.20:1900');

      await notifier.selectCastDevice(cast.devices.single);
      cast = container.read(extensionsControllerProvider).cast;
      expect(cast.selected!.location, 'http://192.168.1.20:1900/desc.xml');
      expect(
        bridge.castDescriptionLocation,
        'http://192.168.1.20:1900/desc.xml',
      );
      expect(cast.description!.friendlyName, 'Living Room TV');
      expect(cast.description!.manufacturer, 'Example Corp');
      expect(cast.description!.modelName, 'MediaRenderer 1');
      expect(cast.description!.udn, 'uuid:tv-1');

      await notifier.startCastMediaServer();
      cast = container.read(extensionsControllerProvider).cast;
      expect(bridge.castMediaServerStartCalls, 1);
      expect(bridge.castMediaServerStartPort, 0);
      expect(cast.serverBaseUrl, 'http://192.168.1.5:45678/secret-token');
      expect(cast.serverPort, 45678);

      await notifier.addCastLocalFile(
        name: 'track.flac',
        path: r'C:\Music\track.flac',
      );
      cast = container.read(extensionsControllerProvider).cast;
      expect(bridge.castAddFileCalls.single, (
        name: 'track.flac',
        path: r'C:\Music\track.flac',
      ));
      expect(cast.mediaUrl, 'http://192.168.1.5:45678/secret-token/track.flac');

      await notifier.addCastProxy(
        name: 'radio',
        url: 'https://stream.example.org/live.mp3',
      );
      cast = container.read(extensionsControllerProvider).cast;
      expect(bridge.castAddProxyCalls.single, (
        name: 'radio',
        url: 'https://stream.example.org/live.mp3',
      ));
      expect(cast.mediaUrl, 'http://192.168.1.5:45678/secret-token/radio');

      await notifier.playOnCastDevice();
      expect(bridge.castControlCalls.map((call) => call.action).toList(), [
        'set_uri',
        'play',
      ]);
      expect(
        bridge.castControlCalls.first.locationUrl,
        'http://192.168.1.20:1900/desc.xml',
      );
      expect(jsonDecode(bridge.castControlCalls.first.argsJson), {
        'uri': 'http://192.168.1.5:45678/secret-token/radio',
      });

      bridge.castControlResponses['transport_info'] = jsonEncode({
        'state': 'PLAYING',
        'status': 'OK',
        'media_duration': '00:03:00',
        'current_uri': 'http://192.168.1.5:45678/secret-token/radio',
      });
      bridge.castControlResponses['volume'] = jsonEncode({'volume': 33});
      await notifier.refreshCastTransport();
      cast = container.read(extensionsControllerProvider).cast;
      expect(cast.transport!.state, 'PLAYING');
      expect(cast.transport!.status, 'OK');
      expect(cast.transport!.mediaDuration, '00:03:00');

      await notifier.castGetVolume();
      expect(container.read(extensionsControllerProvider).cast.volume, 33);
      await notifier.castSeek(42);
      await notifier.castPause();
      await notifier.castSetVolume(55);
      await notifier.castStopPlayback();

      final actions = bridge.castControlCalls
          .map((call) => call.action)
          .toList();
      expect(actions, [
        'set_uri',
        'play',
        'transport_info',
        'volume',
        'seek',
        'pause',
        'volume',
        'stop',
      ]);
      expect(
        jsonDecode(
          bridge.castControlCalls
              .firstWhere((call) => call.action == 'seek')
              .argsJson,
        ),
        {'seconds': 42},
      );
      expect(jsonDecode(bridge.castControlCalls.last.argsJson), isEmpty);
      expect(
        jsonDecode(
          bridge.castControlCalls
              .where((call) => call.action == 'volume')
              .last
              .argsJson,
        ),
        {'set': 55},
      );
      expect(container.read(extensionsControllerProvider).cast.volume, 55);

      await notifier.stopCastMediaServer();
      cast = container.read(extensionsControllerProvider).cast;
      expect(bridge.castMediaServerStopCalls, 1);
      expect(cast.serverBaseUrl, isNull);
      expect(cast.mediaUrl, isNull);
      expect(cast.info, contains('остановлен'));
    },
  );

  testWidgets('discord: toggle persists, presence sync updates and clears', (
    tester,
  ) async {
    final (h, bridge) = (await tester.runAsync(_createExtensionsHarness))!;
    addTearDown(() async {
      await tester.runAsync(h.dispose);
    });
    final container = ProviderContainer(overrides: h.overrides());
    addTearDown(container.dispose);
    bridge.discordAvailableValue = true;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: DiscordPresenceSync())),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));

    expect(container.read(discordConfigProvider).loaded, isTrue);
    expect(container.read(discordConfigProvider).available, isTrue);
    // Disabled by default: no presence calls are made.
    expect(bridge.discordConfigureCalls, isEmpty);
    expect(bridge.discordUpdateCalls, isEmpty);
    expect(bridge.discordClearCalls, 0);
    expect(bridge.discordShutdownCalls, 0);

    final player = container.read(playerControllerProvider.notifier);
    await player.playItem(
      _queueItem('track-1', title: 'Around The World', durationSeconds: 180),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(bridge.discordUpdateCalls, isEmpty);
    expect(bridge.discordClearCalls, 0);

    final discord = container.read(discordConfigProvider.notifier);
    await discord.setClientId('123456789012345678');
    await discord.setEnabled(true);
    expect(h.secrets.secrets.values['discord.client_id'], '123456789012345678');
    expect(h.secrets.secrets.values['discord.enabled'], '1');
    expect(bridge.discordConfigureCalls.single, (
      clientId: '123456789012345678',
      enabled: true,
    ));

    // The config listener schedules the debounced presence update (>= 2 s).
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(bridge.discordUpdateCalls, hasLength(1));
    final first = bridge.discordUpdateCalls.single;
    expect(first['title'], 'Around The World');
    expect(first['artist'], 'Daft Punk');
    expect(first['album'], 'Homework');
    expect(first['positionMs'], 0);
    expect(first['durationMs'], 180000);
    expect(first['paused'], isFalse);

    // Track change is debounced for at least 2 seconds.
    await player.playItem(
      _queueItem('track-2', title: 'One More Time', durationSeconds: 200),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(bridge.discordUpdateCalls, hasLength(1));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(bridge.discordUpdateCalls, hasLength(2));
    expect(bridge.discordUpdateCalls.last['title'], 'One More Time');

    // Stopping playback clears the activity.
    await player.stop();
    await tester.pump();
    await tester.pump();
    expect(bridge.discordClearCalls, 1);

    // Disabling persists '0' and shuts the Rust worker down; no further calls.
    await discord.setEnabled(false);
    expect(h.secrets.secrets.values['discord.enabled'], '0');
    expect(bridge.discordShutdownCalls, 1);
    final updatesBefore = bridge.discordUpdateCalls.length;
    final clearsBefore = bridge.discordClearCalls;
    await player.playItem(_queueItem('track-3', title: 'Veridis Quo'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await player.stop();
    await tester.pump();
    await tester.pump();
    expect(bridge.discordUpdateCalls.length, updatesBefore);
    expect(bridge.discordClearCalls, clearsBefore);
  });

  test('mpd: auto-start, state push, command application and stop', () async {
    final (h, bridge) = await _createExtensionsHarness();
    addTearDown(h.dispose);
    h.secrets.secrets.values['mpd.enabled'] = '1';
    h.secrets.secrets.values['mpd.port'] = '6605';
    bridge.mpdStartJson = '{"port":6605}';
    bridge.mpdPollBatches = [
      jsonEncode([
        {'cmd': 'volume', 'value': 40},
        {'cmd': 'pause', 'value': true},
        {'cmd': 'next'},
      ]),
    ];
    final container = ProviderContainer(overrides: h.overrides());
    addTearDown(container.dispose);

    final player = container.read(playerControllerProvider.notifier);
    await player.playQueue([
      _queueItem('track-1', title: 'Around The World'),
      _queueItem('track-2', title: 'One More Time'),
    ]);

    final notifier = container.read(extensionsControllerProvider.notifier);
    await notifier.initialize();

    var ext = container.read(extensionsControllerProvider);
    expect(ext.mpd.enabled, isTrue);
    expect(ext.mpd.running, isTrue);
    expect(ext.mpd.boundPort, 6605);
    expect(bridge.mpdStartPorts, [6605]);

    await _waitUntil(
      () =>
          bridge.mpdStateJsonCalls.length >= 2 &&
          container.read(playerControllerProvider).currentIndex == 1 &&
          (container.read(playerControllerProvider).volume - 0.4).abs() < 0.001,
    );
    expect(bridge.mpdPollCalls, greaterThanOrEqualTo(1));

    final firstState =
        jsonDecode(bridge.mpdStateJsonCalls.first) as Map<String, dynamic>;
    expect(firstState['state'], 'play');
    expect(firstState['volume'], 100);
    expect(firstState['repeat'], isFalse);
    expect(firstState['random'], isFalse);
    expect(firstState['single'], isFalse);
    expect(firstState['consume'], isFalse);
    expect(firstState['current_index'], 0);
    final queue = firstState['queue'] as List;
    expect(queue, hasLength(2));
    expect(queue[0]['id'], 1);
    expect(queue[0]['file'], r'C:\Music\track-1.flac');
    expect(queue[0]['title'], 'Around The World');
    expect(queue[0]['artist'], 'Daft Punk');
    expect(queue[0]['album'], 'Homework');
    expect(queue[0]['duration_s'], 180);
    expect(queue[0]['track'], isNull);
    expect(queue[1]['id'], 2);
    expect(queue[1]['file'], r'C:\Music\track-2.flac');

    final lastState =
        jsonDecode(bridge.mpdStateJsonCalls.last) as Map<String, dynamic>;
    expect(lastState['state'], 'play');
    expect(lastState['volume'], 40);
    expect(lastState['current_index'], 1);

    await notifier.stopMpd();
    expect(bridge.mpdStopCalls, 1);
    expect(h.secrets.secrets.values['mpd.enabled'], '0');
    ext = container.read(extensionsControllerProvider);
    expect(ext.mpd.running, isFalse);
    expect(ext.mpd.enabled, isFalse);
    final pushesAfterStop = bridge.mpdStateJsonCalls.length;
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(bridge.mpdStateJsonCalls.length, pushesAfterStop);

    await notifier.setMpdEnabled(true);
    expect(bridge.mpdStartPorts, [6605, 6605]);
    expect(container.read(extensionsControllerProvider).mpd.running, isTrue);
    await notifier.setMpdEnabled(false);
    expect(bridge.mpdStopCalls, 2);
  });

  testWidgets('ExtensionsPage renders all sections and controls', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final (h, bridge) = (await tester.runAsync(_createExtensionsHarness))!;
    addTearDown(() async {
      await tester.runAsync(h.dispose);
    });
    bridge.pluginFixtures.add(_pluginJson('lyrics-lrc', name: 'LRCLIB Bridge'));
    final pluginsDir = Directory(p.join(h.tempDir.path, 'plugins'));
    await tester.runAsync(() async {
      await pluginsDir.create(recursive: true);
      await File(p.join(pluginsDir.path, 'trusted_keys.json')).writeAsString(
        jsonEncode([
          {'id': 'publisher', 'public_key_hex': 'ab' * 32},
        ]),
      );
    });
    final container = ProviderContainer(overrides: h.overrides());
    addTearDown(container.dispose);
    await tester.runAsync(
      () => container.read(extensionsControllerProvider.notifier).initialize(),
    );
    await tester.runAsync(
      () => container.read(discordConfigProvider.notifier).initialize(),
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: OmniTheme.dark(),
          home: const ExtensionsPage(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // Plugins section.
    expect(find.text('Расширения'), findsWidgets);
    expect(find.text('ПЛАГИНЫ'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extensions-plugins-refresh')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extensions-plugins-install-dir')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extensions-plugins-repo-url')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extensions-plugins-repo-id')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extensions-plugins-repo-install')),
      findsOneWidget,
    );
    expect(find.text('LRCLIB Bridge · v1.0.0'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extensions-plugin-toggle-lyrics-lrc')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extensions-plugin-remove-lyrics-lrc')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extensions-trusted-key-add')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extensions-trusted-key-remove-publisher')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extensions-trusted-keys-note')),
      findsOneWidget,
    );

    // Cast / DLNA section.
    expect(find.text('CAST / DLNA'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extensions-cast-discover')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extensions-cast-server-start')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extensions-cast-file-path')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extensions-cast-proxy-url')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('extensions-cast-play')), findsOneWidget);
    expect(find.byKey(const ValueKey('extensions-cast-pause')), findsOneWidget);
    expect(find.byKey(const ValueKey('extensions-cast-stop')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extensions-cast-transport')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extensions-cast-volume-get')),
      findsOneWidget,
    );

    // Discord section.
    expect(find.text('DISCORD RICH PRESENCE'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extensions-discord-enabled')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extensions-discord-client-id')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extensions-discord-save-id')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extensions-discord-availability')),
      findsOneWidget,
    );

    // MPD section.
    expect(find.text('MPD СЕРВЕР'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extensions-mpd-enabled')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('extensions-mpd-port')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extensions-mpd-port-save')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('extensions-mpd-start')), findsOneWidget);
    expect(find.byKey(const ValueKey('extensions-mpd-stop')), findsOneWidget);
    expect(find.byKey(const ValueKey('extensions-mpd-status')), findsOneWidget);
  });
}
