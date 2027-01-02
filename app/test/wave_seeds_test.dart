import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/wave/wave_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';

String _readMigration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

Future<(AppDatabase, Directory)> _openDb() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-wave-seeds-');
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

ProviderContainer _container({
  required AppDatabase db,
  required Directory dir,
  required FakeCoreBridge bridge,
}) {
  return ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      audioEngineProvider.overrideWithValue(FakeAudioEngine()),
      coreBridgeProvider.overrideWithValue(bridge),
      vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
      secretStoreProvider.overrideWithValue(FakeSecretStore()),
      storageRootProvider.overrideWithValue(dir.path),
      platformServicesProvider.overrideWithValue(FakePlatformServices()),
    ],
  );
}

/// Records every catalog query issued during online wave expansion and answers each with one
/// distinct track so the pool stays non-empty.
class _SeedRecordingBridge extends FakeCoreBridge {
  final List<String> catalogQueries = [];
  int _nextId = 0;

  @override
  Future<rust.CatalogSearchResponse> catalogSearch({
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
    required bool includeYtm,
  }) async {
    catalogQueries.add(query);
    _nextId++;
    return rust.CatalogSearchResponse(
      tracks: [
        rust.CanonicalTrack(
          id: 'seed-$_nextId',
          title: 'Трек $_nextId',
          artists: ['Артист $_nextId'],
          album: null,
          year: null,
          trackNumber: null,
          durationMs: BigInt.from(180000),
          isrc: null,
          isExplicit: false,
          hasCleanVersion: false,
          coverUrl: null,
          localCoverPath: null,
          localPath: null,
          cacheStatus: rust.CacheStatus.metadata,
          bitrateKbps: null,
          container: null,
          codec: null,
          addedAtMs: 1700000000000,
          sourceHints: const {},
          cue: null,
        ),
      ],
      providersOk: const ['deezer', 'itunes'],
      providerErrors: const [],
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('online wave seeds strip taste-weight prefixes and keep RU seeds for the Russian wave', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    // Real taste weights are keyed `artist:...` / `track:<uuid>` / `genre:...`; feeding the raw
    // keys to the catalog produced unrelated junk and collapsed the wave to one track.
    await db.saveTasteWeights('day', {
      'artist:кино': 4.0,
      'artist:BIGVIZA': 2.0,
      'artist:Pentatonix': 1.0,
      'track:123e4567-e89b-12d3-a456-426614174000': 9.0,
      'genre:pop': 5.0,
    });
    final bridge = _SeedRecordingBridge();
    final container = _container(db: db, dir: dir, bridge: bridge);
    addTearDown(container.dispose);
    await container
        .read(appSettingsProvider.notifier)
        .setWaveConfig(
          mood: 'any',
          vocalMode: 'russian',
          discoveryRatio: 0.35,
          historyHours: 72,
        );
    final controller = container.read(waveControllerProvider.notifier);
    await controller.generate();

    final queries = bridge.catalogQueries;
    expect(queries, isNotEmpty);
    // First wave (5 seeds) plus a backup wave because the stub adds only 5 candidates (< 12).
    expect(queries.length, lessThanOrEqualTo(10));
    for (final query in queries) {
      expect(query.contains(':'), isFalse, reason: query);
      expect(query.contains('|'), isFalse, reason: query);
      expect(query.contains('123e4567'), isFalse, reason: query);
    }
    // Two top artists by positive taste weight plus the Russian seeds.
    expect(queries, contains('кино'));
    expect(queries, contains('BIGVIZA'));
    expect(queries, isNot(contains('Pentatonix')));
    expect(queries, containsAll(['Кино', 'Земфира', 'Мираж']));
    // The backup wave brings curated Russian fallback artists when the first wave is thin.
    expect(
      queries.any(
        const [
          'ДДТ',
          'Агата Кристи',
          'Наутилус Помпилиус',
          'Ленинград',
          'Мумий Тролль',
          'Чиж & Co',
        ].contains,
      ),
      isTrue,
      reason: '$queries',
    );

    final state = container.read(waveControllerProvider);
    expect(state.error, isNull);
    expect(state.plan, isNotNull);
    expect(state.plan!.tracks, isNotEmpty);
    expect(state.info, contains('онлайн-каталога'));
  });

  test('foreign wave uses EU-only seeds, skips excluded artists and runs a backup wave', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    await db.saveTasteWeights('day', {
      'artist:Кино': 5.0,
      'artist:Daft Punk': 3.0,
    });
    final bridge = _SeedRecordingBridge();
    final container = _container(db: db, dir: dir, bridge: bridge);
    addTearDown(container.dispose);
    await container
        .read(appSettingsProvider.notifier)
        .setWaveConfig(
          mood: 'any',
          vocalMode: 'foreign',
          discoveryRatio: 0.35,
          historyHours: 72,
        );
    final controller = container.read(waveControllerProvider.notifier);
    controller.updateConfig(
      const rust.WaveConfig(
        mood: rust.WaveMood.any,
        discoveryRatio: 0.35,
        vocalMode: rust.VocalMode.foreign,
        excludeArtists: ['Кино'],
        historyWindowHours: 72,
      ),
    );
    await controller.generate();

    final queries = bridge.catalogQueries;
    expect(queries, contains('Daft Punk'));
    // Excluded artist must not be used as a seed; foreign mode never mixes Russian seeds.
    expect(queries, isNot(contains('Кино')));
    expect(
      queries,
      containsAll(['The Weeknd', 'Coldplay']),
      reason: '$queries',
    );
    expect(
      queries.any(
        const [
          'Linkin Park',
          'Imagine Dragons',
          'Ed Sheeran',
          'Billie Eilish',
          'Radiohead',
          'Queen',
        ].contains,
      ),
      isTrue,
      reason: 'backup wave must add foreign fallback seeds: $queries',
    );
    final state = container.read(waveControllerProvider);
    expect(state.error, isNull);
    expect(state.plan!.tracks, isNotEmpty);
  });
}
