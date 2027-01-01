import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/radio/radio_catalog.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';
import 'support/harness.dart';

class _ListenBridge extends FakeCoreBridge {
  final listenCalls = <String>[];

  @override
  Future<void> deezerLogListen({
    required String trackId,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    listenCalls.add(trackId);
  }
}

rust.CanonicalTrack _deezerTrack({String deezerId = '3135556'}) {
  return rust.CanonicalTrack(
    id: 'deezer-track-1',
    title: 'Harder, Better, Faster, Stronger',
    artists: const ['Daft Punk'],
    album: 'Discovery',
    durationMs: BigInt.from(224000),
    isExplicit: false,
    hasCleanVersion: false,
    cacheStatus: rust.CacheStatus.metadata,
    addedAtMs: 1700000000000,
    sourceHints: {'youtube': 'video-1', 'deezer': deezerId},
  );
}

Future<(Harness, _ListenBridge)> _setup() async {
  final tempDir = Directory.systemTemp.createTempSync('omnimusic-listen-log-');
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
  final bridge = _ListenBridge();
  final radioJson = File('../assets/radio_stations_fallback.json')
      .readAsStringSync();
  final harness = Harness(
    bridge: bridge,
    engine: FakeAudioEngine(),
    secrets: FakeVpnSecretStore(),
    db: db,
    tempDir: tempDir,
    radio: parseRadioCatalog(radioJson),
  );
  return (harness, bridge);
}

ProviderContainer _container(Harness h) =>
    ProviderContainer(overrides: h.overrides());

void main() {
  test('Deezer listen log is off by default', () async {
    final (h, bridge) = await _setup();
    addTearDown(h.dispose);
    final container = _container(h);
    addTearDown(container.dispose);

    final controller = container.read(playerControllerProvider.notifier);
    await controller.playItem(PlayerQueueItem.fromYoutubeTrack(_deezerTrack()));
    await Future<void>.delayed(Duration.zero);

    expect(h.engine.requests, isNotEmpty);
    expect(bridge.listenCalls, isEmpty);
  });

  test('Deezer listen log reports the deezer id when enabled', () async {
    final (h, bridge) = await _setup();
    addTearDown(h.dispose);
    final container = _container(h);
    addTearDown(container.dispose);

    await container.read(appSettingsProvider.notifier).setDeezerListenLog(true);

    final controller = container.read(playerControllerProvider.notifier);
    await controller.playItem(
      PlayerQueueItem.fromYoutubeTrack(_deezerTrack(deezerId: '999888')),
    );
    await Future<void>.delayed(Duration.zero);

    expect(bridge.listenCalls, ['999888']);
  });

  test('Deezer listen log is skipped in incognito mode', () async {
    final (h, bridge) = await _setup();
    addTearDown(h.dispose);
    final container = _container(h);
    addTearDown(container.dispose);

    await container.read(appSettingsProvider.notifier).setDeezerListenLog(true);
    await container.read(appSettingsProvider.notifier).setIncognito(true);

    final controller = container.read(playerControllerProvider.notifier);
    await controller.playItem(PlayerQueueItem.fromYoutubeTrack(_deezerTrack()));
    await Future<void>.delayed(Duration.zero);

    expect(bridge.listenCalls, isEmpty);
  });

  test('Deezer listen log ignores tracks without a deezer hint', () async {
    final (h, bridge) = await _setup();
    addTearDown(h.dispose);
    final container = _container(h);
    addTearDown(container.dispose);

    await container.read(appSettingsProvider.notifier).setDeezerListenLog(true);

    final controller = container.read(playerControllerProvider.notifier);
    await controller.playItem(PlayerQueueItem.fromYoutubeTrack(ytTrack()));
    await Future<void>.delayed(Duration.zero);

    expect(bridge.listenCalls, isEmpty);
  });
}
