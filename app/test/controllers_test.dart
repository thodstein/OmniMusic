import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/crash_guard.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/radio/radio_catalog.dart';
import 'package:omnimusic/features/vpn/vpn_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;

import 'support/fakes.dart';

void main() {
  test(
    'curated radio fallback catalog parses and filters RU/EU/FLAC stations',
    () {
      final raw = File('../assets/radio_stations_fallback.json')
          .readAsStringSync();
      final stations = parseRadioCatalog(raw);
      expect(stations.length, greaterThanOrEqualTo(8));
      expect(stations.any((s) => s.isRussian), isTrue);
      expect(stations.any((s) => !s.isRussian), isTrue);
      expect(stations.any((s) => s.isLossless), isTrue);
      expect(
        filterRadioStations(
          stations,
          RadioFilter.russia,
        ).every((s) => s.isRussian),
        isTrue,
      );
      expect(
        filterRadioStations(
          stations,
          RadioFilter.world,
        ).every((s) => !s.isRussian),
        isTrue,
      );
      expect(
        filterRadioStations(
          stations,
          RadioFilter.lossless,
        ).every((s) => s.isLossless),
        isTrue,
      );
      expect(
        stations
            .where((s) => s.isRussian)
            .every((s) => s.regionRoute == 'DirectRF'),
        isTrue,
      );
      expect(
        stations
            .where((s) => !s.isRussian)
            .every((s) => s.regionRoute == 'ProxyEU'),
        isTrue,
      );
      expect(
        () => parseRadioCatalog('{"stations":"nope"}'),
        throwsFormatException,
      );
      expect(
        () => parseRadioCatalog(
          '{"stations":[{"id":"x","name":"X","stream_url":"ftp://bad"}]}',
        ),
        throwsFormatException,
      );
    },
  );

  test('crash guard writes timestamped reports and never throws on missing directories', () async {
    final dir = Directory.systemTemp.createTempSync('omnimusic-crash-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = await CrashGuard.writeReport(
      '${dir.path}/nested/crashes',
      source: 'flutter',
      error: 'boom',
      stack: '#0 main',
      context: 'test',
    );
    expect(path, isNotNull);
    final file = File(path!);
    expect(file.existsSync(), isTrue);
    final content = file.readAsStringSync();
    expect(content, contains('source: flutter'));
    expect(content, contains('error: boom'));
    expect(content, contains('#0 main'));
  });

  test('VPN controller initializes from secure storage, toggles proxy and refreshes fastest node', () async {
    final bridge = FakeCoreBridge();
    final secrets = FakeVpnSecretStore();
    secrets.values['mode'] = 'auto';
    secrets.values['port'] = '10809';
    secrets.values['nodes'] = 'vless://node@example.org:443#StoredNode';
    secrets.values['sub'] = 'https://vpn.example.org/sub';
    bridge.subscriptionPayload = 'trojan://pw@example.org:443#SubNode';
    final container = ProviderContainer(
      overrides: [
        coreBridgeProvider.overrideWithValue(bridge),
        vpnSecretStoreProvider.overrideWithValue(secrets),
      ],
    );
    addTearDown(container.dispose);

    final controller = container.read(vpnControllerProvider.notifier);
    await controller.initialize();
    var state = container.read(vpnControllerProvider);
    expect(state.initialized, isTrue);
    expect(state.port, 10809);
    expect(state.mode, rust.VpnMode.auto);
    expect(state.subscriptionUrl, 'https://vpn.example.org/sub');
    expect(state.nodes, hasLength(1));
    expect(state.hasSavedNodes, isTrue);
    if (Platform.isWindows) {
      expect(bridge.initializedBinaryPath, isNotNull);
    } else if (!Platform.isAndroid) {
      expect(bridge.initializedBinaryPath, isNull);
    }

    await controller.toggle();
    state = container.read(vpnControllerProvider);
    expect(state.isRunning, isTrue);
    expect(state.status.proxyPort, 10809);
    expect(bridge.lastStartPayload, contains('vless://node@example.org'));

    await controller.refreshAndSelectFastest();
    state = container.read(vpnControllerProvider);
    expect(bridge.fetchSubscriptionCalls, 1);
    expect(bridge.selectFastestCalls, 1);
    expect(secrets.values['nodes'], contains('trojan://pw@example.org'));
    expect(
      state.isRunning,
      isTrue,
      reason: 'running proxy must restart on the new fastest node',
    );
    expect(state.nodes.single.latencyMs, 37);
    expect(state.status.latencyMs, 37);

    await controller.toggle();
    expect(container.read(vpnControllerProvider).isRunning, isFalse);
    expect(bridge.stopCalls, greaterThanOrEqualTo(2));

    await controller.setPort(80);
    expect(container.read(vpnControllerProvider).error, contains('1024'));
    await controller.setPort(10900);
    expect(secrets.values['port'], '10900');
  });

  test(
    'player controller plays CUE slice bounds and YTM via active proxy port',
    () async {
      final bridge = FakeCoreBridge();
      final engine = FakeAudioEngine();
      final secrets = FakeVpnSecretStore();
      final container = ProviderContainer(
        overrides: [
          coreBridgeProvider.overrideWithValue(bridge),
          audioEngineProvider.overrideWithValue(engine),
          vpnSecretStoreProvider.overrideWithValue(secrets),
        ],
      );
      addTearDown(container.dispose);
      final vpn = container.read(vpnControllerProvider.notifier);
      await vpn.initialize();
      await vpn.toggle();

      final player = container.read(playerControllerProvider.notifier);
      final cueTrack = rust.CanonicalTrack(
        id: 'cue-1',
        title: 'Cue Song',
        artists: const ['Artist'],
        durationMs: BigInt.from(60000),
        isExplicit: false,
        hasCleanVersion: false,
        localPath: r'D:\Music\album.flac',
        cacheStatus: rust.CacheStatus.downloaded,
        codec: rust.AudioCodec.flac,
        addedAtMs: 1,
        sourceHints: const {'local': 'album.flac'},
        cue: rust.CueSlice(
          cuePath: r'D:\Music\album.cue',
          trackNumber: 2,
          index00Ms: BigInt.zero,
          index01Ms: BigInt.from(5000),
          endMs: BigInt.from(65000),
          fileName: 'album.flac',
        ),
      );
      await player.playQueue([PlayerQueueItem.fromLocalTrack(cueTrack)]);
      await Future<void>.delayed(Duration.zero);
      expect(
        engine.requests.last.uri,
        Uri.file(r'D:\Music\album.flac').toString(),
      );
      expect(
        engine.requests.last.startPosition,
        const Duration(milliseconds: 5000),
      );
      expect(
        engine.requests.last.endPosition,
        const Duration(milliseconds: 65000),
      );
      expect(container.read(playerControllerProvider).audio.playing, isTrue);

      await player.playItem(PlayerQueueItem.fromYoutubeTrack(ytTrack()));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.lastResolveVideoId, 'K0HSD_i2DvA');
      expect(bridge.lastResolveMode, rust.VpnMode.auto);
      expect(bridge.lastResolveSocksPort, 10808);
      expect(engine.requests.last.uri, contains('videoplayback'));
      expect(engine.requests.last.headers['User-Agent'], 'OmniMusic/test');
      expect(container.read(playerControllerProvider).audio.playing, isTrue);

      await engine.onNext!.call();
      await player.stop();
      expect(container.read(playerControllerProvider).current, isNull);
    },
  );
}
