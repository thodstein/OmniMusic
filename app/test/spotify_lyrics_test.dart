import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';

String _readMigration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

Future<(AppDatabase, Directory)> _openDb() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-spotify-lyrics-');
  final migrations = parseMigrations({
    '0001_initial.sql': _readMigration('0001_initial.sql'),
    '0002_sprints_2_7.sql': _readMigration('0002_sprints_2_7.sql'),
    '0003_sprint_extensions.sql': _readMigration('0003_sprint_extensions.sql'),
    '0004_0_2_trackers_podcasts.sql': _readMigration(
      '0004_0_2_trackers_podcasts.sql',
    ),
    '0005_0_3_podcast_state.sql': _readMigration('0005_0_3_podcast_state.sql'),
  });
  final (db, _) = await AppDatabase.open(
    p.join(dir.path, 'omnimusic.sqlite'),
    migrations,
    backupDir: p.join(dir.path, 'backups'),
  );
  return (db, dir);
}

ProviderContainer _container({
  required AppDatabase db,
  required Directory dir,
  required FakeCoreBridge bridge,
}) {
  final container = ProviderContainer(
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
  addTearDown(container.dispose);
  return container;
}

/// A YouTube-backed catalog track that optionally carries a Spotify source hint, i.e. the
/// exact shape the resolver produces for cross-linked catalog tracks.
rust.CanonicalTrack _catalogTrack({String? spotifyId}) {
  return rust.CanonicalTrack(
    id: 'track-spotify-lyrics',
    title: 'Instant Crush',
    artists: const ['Daft Punk'],
    album: 'Random Access Memories',
    durationMs: BigInt.from(337000),
    isExplicit: false,
    hasCleanVersion: false,
    cacheStatus: rust.CacheStatus.metadata,
    addedAtMs: 1700000000000,
    sourceHints: {'youtube': 'yQ2Bq6mV1zk', 'spotify': ?spotifyId},
  );
}

/// Fake bridge with an empty regular lyrics result and a scripted Spotify color-lyrics answer.
class _LyricsBridge extends FakeCoreBridge {
  rust.LyricsBundle fetchResult = const rust.LyricsBundle(
    lyrics: null,
    translation: null,
    attempts: ['lrclib'],
  );
  String? spotifyJson;
  Object? spotifyError;
  final List<Map<String, Object?>> spotifyRequests = [];

  @override
  Future<rust.LyricsBundle> lyricsFetch({
    required rust.CanonicalTrack track,
    String? translateTo,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => fetchResult;

  @override
  Future<String?> spotifyLyricsJson({
    required String trackId,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    spotifyRequests.add({
      'trackId': trackId,
      'mode': mode,
      'socksPort': socksPort,
    });
    if (spotifyError != null) throw spotifyError!;
    return spotifyJson;
  }
}

const _lyricsKey = 'daft punk|instant crush';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('synced Spotify color-lyrics fill the pipeline and are cached when regular providers fail', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bridge = _LyricsBridge()
      ..spotifyJson = jsonEncode({
        'synced': true,
        'sync_type': 'LINE_SYNCED',
        'language': 'en',
        'lines': [
          {'start_ms': 0, 'words': '   '},
          {'start_ms': 12000, 'words': ' One more time '},
          {'start_ms': 25000, 'words': 'We gonna celebrate'},
        ],
      });
    final container = _container(db: db, dir: dir, bridge: bridge);
    final controller = container.read(playerControllerProvider.notifier);

    await controller.playItem(
      PlayerQueueItem.fromYoutubeTrack(_catalogTrack(spotifyId: 'sp-42')),
    );
    await pumpEventQueue();
    await controller.fetchLyrics();

    final state = container.read(playerControllerProvider);
    expect(state.lyricsError, isNull);
    expect(state.lyricsVisible, isTrue);
    expect(state.lyrics?.lyrics?.provider, 'Spotify');
    expect(state.lyrics?.lyrics?.language, 'en');
    expect(state.lyrics?.lyrics?.plain, isNull);
    expect(state.lyrics?.translation, isNull);
    expect(state.lyrics?.attempts, ['lrclib', 'spotify']);
    expect(
      state.lyrics?.lyrics?.synced
          .map((line) => (line.timestampMs.toInt(), line.text))
          .toList(),
      [(12000, 'One more time'), (25000, 'We gonna celebrate')],
    );
    expect(
      controller.currentLyricLine(const Duration(seconds: 30))?.text,
      'We gonna celebrate',
    );
    expect(bridge.spotifyRequests.single, {
      'trackId': 'sp-42',
      'mode': rust.VpnMode.directOnly,
      'socksPort': null,
    });

    final cached = await db.loadLyricsCache(_lyricsKey);
    expect(cached?.lyrics?.provider, 'Spotify');
    expect(cached?.lyrics?.synced, hasLength(2));
    expect(cached?.lyrics?.synced.first.timestampMs.toInt(), 12000);
  });

  test(
    'unsynced Spotify lyrics surface as plain text without timed lines',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = _LyricsBridge()
        ..spotifyJson = jsonEncode({
          'synced': false,
          'sync_type': null,
          'language': 'en',
          'lines': [
            {'start_ms': 0, 'words': 'First line'},
            {'start_ms': 0, 'words': 'Second line'},
          ],
        });
      final container = _container(db: db, dir: dir, bridge: bridge);
      final controller = container.read(playerControllerProvider.notifier);

      await controller.playItem(
        PlayerQueueItem.fromYoutubeTrack(_catalogTrack(spotifyId: 'sp-7')),
      );
      await pumpEventQueue();
      await controller.fetchLyrics();

      final state = container.read(playerControllerProvider);
      expect(state.lyricsError, isNull);
      expect(state.lyricsVisible, isTrue);
      expect(state.lyrics?.lyrics?.provider, 'Spotify');
      expect(state.lyrics?.lyrics?.plain, 'First line\nSecond line');
      expect(state.lyrics?.lyrics?.synced, isEmpty);
      expect(state.richLyrics, isNull);
      expect(bridge.spotifyRequests.single['trackId'], 'sp-7');
      expect(
        (await db.loadLyricsCache(_lyricsKey))?.lyrics?.plain,
        'First line\nSecond line',
      );
    },
  );

  test(
    'tracks without a Spotify hint never call the Spotify lyrics bridge',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = _LyricsBridge()
        ..spotifyJson = jsonEncode({
          'synced': true,
          'sync_type': 'LINE_SYNCED',
          'lines': [
            {'start_ms': 1000, 'words': 'Should not be used'},
          ],
        });
      final container = _container(db: db, dir: dir, bridge: bridge);
      final controller = container.read(playerControllerProvider.notifier);

      await controller.playItem(
        PlayerQueueItem.fromYoutubeTrack(_catalogTrack()),
      );
      await pumpEventQueue();
      await controller.fetchLyrics();

      final state = container.read(playerControllerProvider);
      expect(bridge.spotifyRequests, isEmpty);
      expect(state.lyrics, isNull);
      expect(state.lyricsError, 'Текст не найден');
    },
  );

  test(
    'Spotify fallback is skipped when the regular providers found lyrics',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = _LyricsBridge()
        ..fetchResult = rust.LyricsBundle(
          lyrics: rust.LyricsPayload(
            provider: 'lrclib',
            plain: 'Around the world',
            synced: [
              rust.LyricsLine(
                timestampMs: BigInt.zero,
                text: 'Around the world',
              ),
            ],
            language: 'en',
          ),
          attempts: const ['lrclib'],
        )
        ..spotifyJson = jsonEncode({
          'synced': true,
          'lines': [
            {'start_ms': 5000, 'words': 'Spotify copy'},
          ],
        });
      final container = _container(db: db, dir: dir, bridge: bridge);
      final controller = container.read(playerControllerProvider.notifier);

      await controller.playItem(
        PlayerQueueItem.fromYoutubeTrack(_catalogTrack(spotifyId: 'sp-99')),
      );
      await pumpEventQueue();
      await controller.fetchLyrics();

      final state = container.read(playerControllerProvider);
      expect(bridge.spotifyRequests, isEmpty);
      expect(state.lyrics?.lyrics?.provider, 'lrclib');
      expect(state.lyrics?.attempts, ['lrclib']);
      expect(state.lyricsError, isNull);
    },
  );

  test(
    'Spotify errors and malformed payloads degrade to the regular result',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = _LyricsBridge()
        ..spotifyError = Exception('Spotify: нет сессии');
      final container = _container(db: db, dir: dir, bridge: bridge);
      final controller = container.read(playerControllerProvider.notifier);

      await controller.playItem(
        PlayerQueueItem.fromYoutubeTrack(_catalogTrack(spotifyId: 'sp-1')),
      );
      await pumpEventQueue();
      await controller.fetchLyrics();

      var state = container.read(playerControllerProvider);
      expect(bridge.spotifyRequests, hasLength(1));
      expect(state.lyrics, isNull);
      expect(state.lyricsError, 'Текст не найден');
      expect(state.lyricsLoading, isFalse);

      bridge
        ..spotifyError = null
        ..spotifyJson = 'not json';
      await controller.fetchLyrics();
      state = container.read(playerControllerProvider);
      expect(bridge.spotifyRequests, hasLength(2));
      expect(state.lyrics, isNull);
      expect(state.lyricsError, 'Текст не найден');
    },
  );
}
