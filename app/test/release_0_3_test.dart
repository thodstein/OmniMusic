import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart'
    show Color, NoSplash, VisualDensity;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/theme.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/playlists/playlists_controller.dart';
import 'package:omnimusic/features/podcasts/podcasts_controller.dart';
import 'package:omnimusic/features/trackers/tracker_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';

String _readMigration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

Future<(AppDatabase, Directory)> _openDb() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-0-3-');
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

class _Bridge03 extends FakeCoreBridge {
  bool failLastfm = false;
  bool failListenbrainz = false;
  int cleanCalls = 0;
  String lastRules = '';
  final List<String> lastfmNowPlayingTitles = [];
  final List<String> listenbrainzPlayingTitles = [];
  final List<String> scrobbledTitles = [];
  final List<String> batchListensJson = [];
  int failBatch = 0;
  int downloadCalls = 0;
  String? lastDownloadDest;

  @override
  Future<String> scrobbleCleanMetadata({
    required String artist,
    required String title,
    required String rulesJson,
  }) async {
    cleanCalls++;
    lastRules = rulesJson;
    if (rulesJson.contains('REMOVE_ME')) {
      return jsonEncode({
        'artist': artist.trim(),
        'title': title.replaceAll('REMOVE_ME', '').trim(),
      });
    }
    return jsonEncode({'artist': artist, 'title': title});
  }

  @override
  Future<String> lastfmAuth({
    required String apiKey,
    required String apiSecret,
    required String username,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => 'session-03';

  @override
  Future<void> lastfmNowPlaying({
    required String apiKey,
    required String apiSecret,
    required String sessionKey,
    required String artist,
    required String title,
    String? album,
    required BigInt durationMs,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    lastfmNowPlayingTitles.add(title);
  }

  @override
  Future<void> lastfmScrobble({
    required String apiKey,
    required String apiSecret,
    required String sessionKey,
    required String artist,
    required String title,
    String? album,
    required int timestamp,
    required BigInt durationMs,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    if (failLastfm) throw StateError('lastfm offline');
    scrobbledTitles.add(title);
  }

  @override
  Future<String> listenbrainzValidateToken({
    required String token,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => 'lbuser';

  @override
  Future<void> listenbrainzPlayingNow({
    required String token,
    required String artist,
    required String title,
    String? album,
    required BigInt durationMs,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    listenbrainzPlayingTitles.add(title);
  }

  @override
  Future<void> listenbrainzScrobble({
    required String token,
    required String artist,
    required String title,
    String? album,
    required int timestamp,
    required BigInt durationMs,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    if (failListenbrainz) throw StateError('listenbrainz offline');
    scrobbledTitles.add('lb:$title');
  }

  @override
  Future<int> listenbrainzSubmitBatch({
    required String token,
    required String listensJson,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    if (failBatch > 0) {
      failBatch--;
      throw StateError('batch offline');
    }
    batchListensJson.add(listensJson);
    return (jsonDecode(listensJson) as List).length;
  }

  static final _show = rust.PodcastShow(
    id: 'itunes:9',
    title: 'Show 03',
    author: 'Author',
    feedUrl: 'https://feeds.example.com/03.xml',
    artworkUrl: 'https://img/03.jpg',
    description: 'Desc',
    episodeCount: 1,
  );

  static final _episode = rust.PodcastEpisode(
    id: 'podcast:ep-03',
    showTitle: 'Show 03',
    title: 'Episode 03',
    description: 'Third',
    audioUrl: 'https://cdn.example.com/ep3.mp3',
    durationMs: BigInt.from(600000),
    publishedAtMs: 1727874000000,
    artworkUrl: 'https://img/03.jpg',
  );

  @override
  Future<List<rust.PodcastShow>> podcastSearch({
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => [_show];

  @override
  Future<rust.PodcastFeed> podcastFetchFeed({
    required String feedUrl,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => rust.PodcastFeed(show_: _show, episodes: [_episode]);

  @override
  String podcastExportOpml({required List<rust.PodcastShow> shows}) {
    final items = shows
        .map(
          (s) =>
              '<outline type="rss" text="${s.title}" xmlUrl="${s.feedUrl}"/>',
        )
        .join();
    return '<opml version="2.0"><body>$items</body></opml>';
  }

  @override
  List<rust.PodcastShow> podcastParseOpml({required String xml}) {
    final match = RegExp(r'xmlUrl="([^"]+)"').firstMatch(xml);
    if (match == null) return const [];
    return [
      rust.PodcastShow(
        id: 'feed:imported',
        title: 'Imported Show',
        author: 'OPML',
        feedUrl: match.group(1)!,
        artworkUrl: null,
        description: '',
        episodeCount: 0,
      ),
    ];
  }

  @override
  Future<BigInt> podcastDownloadEpisode({
    required String audioUrl,
    required String destPath,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    downloadCalls++;
    lastDownloadDest = destPath;
    final file = File(destPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes([1, 2, 3, 4, 5]);
    return BigInt.from(5);
  }

  @override
  Future<String> playlistExport({
    required String name,
    required List<rust.CanonicalTrack> tracks,
    required String format,
  }) async {
    if (format == 'json') {
      return jsonEncode({
        'name': name,
        'tracks': [for (final t in tracks) t.title],
      });
    }
    return '#EXTM3U\n${tracks.map((t) => '#EXTINF:-1,${t.title}').join('\n')}';
  }

  @override
  String radioExportM3U({required List<rust.RadioStation> stations}) =>
      '#EXTM3U\n${stations.map((s) => '#EXTINF:-1,${s.name}\n${s.streamUrl}').join('\n')}';
}

Future<
  ({
    ProviderContainer container,
    AppDatabase db,
    Directory dir,
    _Bridge03 bridge,
    FakeSecretStore secrets,
    FakeAudioEngine engine,
  })
>
_container03() async {
  final (db, dir) = await _openDb();
  final bridge = _Bridge03();
  final secrets = FakeSecretStore();
  final engine = FakeAudioEngine();
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      audioEngineProvider.overrideWithValue(engine),
      coreBridgeProvider.overrideWithValue(bridge),
      vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
      secretStoreProvider.overrideWithValue(secrets),
      storageRootProvider.overrideWithValue(dir.path),
      platformServicesProvider.overrideWithValue(FakePlatformServices()),
    ],
  );
  return (
    container: container,
    db: db,
    dir: dir,
    bridge: bridge,
    secrets: secrets,
    engine: engine,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'migration 0005 podcast episode state and playlist reorder/remove',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      const feed = 'https://feeds.example.com/a.xml';
      await db.savePodcastSubscription(feedUrl: feed, title: 'Show');
      await db.savePodcastEpisodeState(
        feedUrl: feed,
        episodeId: 'ep1',
        positionMs: 42000,
        played: true,
        downloadedPath: '/tmp/ep1.mp3',
      );
      var states = await db.podcastEpisodeStates(feed);
      expect(states['ep1']!['position_ms'], 42000);
      expect(states['ep1']!['played'], true);
      expect(states['ep1']!['downloaded_path'], '/tmp/ep1.mp3');
      // Updating played keeps previously downloaded path.
      await db.savePodcastEpisodeState(
        feedUrl: feed,
        episodeId: 'ep1',
        played: false,
      );
      states = await db.podcastEpisodeStates(feed);
      expect(states['ep1']!['played'], false);
      expect(states['ep1']!['downloaded_path'], '/tmp/ep1.mp3');
      expect(states['ep1']!['position_ms'], 42000);

      await db.upsertTracks([
        localTrack(id: 't1', title: 'One'),
        localTrack(id: 't2', title: 'Two'),
        localTrack(id: 't3', title: 'Three'),
      ]);
      final playlistId = await db.createPlaylist(name: 'Order');
      await db.addTrackToPlaylist(playlistId, 't1');
      await db.addTrackToPlaylist(playlistId, 't2');
      await db.addTrackToPlaylist(playlistId, 't3');
      await db.reorderPlaylistTracks(playlistId, ['t3', 't1', 't2']);
      expect(await db.playlistTrackIds(playlistId), ['t3', 't1', 't2']);
      await db.removeTrackFromPlaylist(playlistId, 't1');
      expect(await db.playlistTrackIds(playlistId), ['t3', 't2']);
    },
  );

  test(
    'tracker metadata rules, batch queue export/import and config round-trip',
    () async {
      final ctx = await _container03();
      addTearDown(() async {
        ctx.container.dispose();
        await ctx.db.closeDatabase();
        if (ctx.dir.existsSync()) ctx.dir.deleteSync(recursive: true);
      });
      await ctx.container.read(appSettingsProvider.notifier).load();
      await ctx.container
          .read(appSettingsProvider.notifier)
          .setScrobbleRules('{"rules":[{"pattern":"REMOVE_ME"}]}');
      final tracker = ctx.container.read(trackerControllerProvider.notifier);
      await tracker.configureLastfm(
        apiKey: 'k',
        apiSecret: 's',
        username: 'u',
        password: 'p',
      );
      await tracker.configureListenbrainz('token');

      // Rules are applied to now-playing and scrobble metadata.
      await tracker.onTrackStarted(
        kind: 'youtube',
        title: 'Song REMOVE_ME',
        artists: const ['Artist'],
        durationMs: 200000,
      );
      expect(ctx.bridge.cleanCalls, 1);
      expect(ctx.bridge.lastRules, '{"rules":[{"pattern":"REMOVE_ME"}]}');
      expect(ctx.bridge.lastfmNowPlayingTitles.single, 'Song');
      expect(ctx.bridge.listenbrainzPlayingTitles.single, 'Song');

      ctx.bridge.failLastfm = true;
      ctx.bridge.failListenbrainz = true;
      await tracker.onTrackFinished(
        kind: 'local',
        title: 'Song REMOVE_ME',
        artists: const ['Artist'],
        startedAtMs: 1700000000000,
        playedMs: 150000,
        durationMs: 200000,
        completed: false,
      );
      expect(ctx.bridge.scrobbledTitles, isEmpty);
      expect(await ctx.db.offlineQueueCount(), 2);

      final queueExport = await tracker.exportQueueJson();
      final decoded = jsonDecode(queueExport) as List;
      expect(decoded.length, 2);
      expect((decoded.first as Map)['payload_json'], contains('Song'));
      final pending = await ctx.db.pendingOfflineActions();
      for (final row in pending) {
        await ctx.db.markOfflineAction(row['id'] as int, status: 'done');
      }
      expect(await ctx.db.offlineQueueCount(), 0);
      final imported = await tracker.importQueueJson(queueExport);
      expect(imported, 2);
      expect(await ctx.db.offlineQueueCount(), 2);

      ctx.bridge.failLastfm = true;
      ctx.bridge.failListenbrainz = false;
      ctx.bridge.failBatch = 1;
      await tracker.flushQueue();
      // Both Last.fm and the ListenBrainz batch failed; items keep backoff.
      expect(await ctx.db.offlineQueueCount(), 2);
      final retryRows = await ctx.db.pendingOfflineActions();
      expect(retryRows, isEmpty); // backoff postpones next_attempt
      ctx.bridge.failLastfm = false;
      final raw = await ctx.db.selectRows(
        "SELECT id FROM offline_action_queue WHERE status IN ('pending')",
      );
      for (final row in raw) {
        await ctx.db.markOfflineAction(row.read<int>('id'), status: 'pending');
      }
      await tracker.flushQueue();
      expect(await ctx.db.offlineQueueCount(), 0);
      expect(ctx.bridge.batchListensJson.single, contains('Song'));

      final config = tracker.exportConfigJson();
      await ctx.container
          .read(appSettingsProvider.notifier)
          .setScrobbleRules('{"other":true}');
      await tracker.importConfigJson(config);
      expect(
        ctx.container.read(appSettingsProvider).scrobbleRulesJson,
        '{"rules":[{"pattern":"REMOVE_ME"}]}',
      );
      expect(ctx.container.read(appSettingsProvider).lastfmEnabled, isTrue);
    },
  );

  test('podcasts OPML, download cache and listened state', () async {
    final ctx = await _container03();
    addTearDown(() async {
      ctx.container.dispose();
      await ctx.db.closeDatabase();
      if (ctx.dir.existsSync()) ctx.dir.deleteSync(recursive: true);
    });
    final podcasts = ctx.container.read(podcastsControllerProvider.notifier);
    await podcasts.loadSubscriptions();
    await podcasts.search('show');
    final show = ctx.container.read(podcastsControllerProvider).results.single;
    await podcasts.subscribe(show);
    final opml = podcasts.exportOpml();
    expect(opml, contains('xmlUrl="https://feeds.example.com/03.xml"'));

    await ctx.db.deletePodcastSubscription(show.feedUrl);
    await podcasts.loadSubscriptions();
    expect(
      ctx.container.read(podcastsControllerProvider).subscriptions,
      isEmpty,
    );
    final imported = await podcasts.importOpml(
      '<opml version="2.0"><body><outline text="Imported" xmlUrl="https://feeds.example.com/03.xml"/></body></opml>',
    );
    expect(imported, 1);
    expect(
      ctx.container.read(podcastsControllerProvider).subscriptions.length,
      1,
    );

    await podcasts.openFeed(show.feedUrl);
    final feed = ctx.container.read(podcastsControllerProvider).feed!;
    final episode = feed.episodes.single;
    expect(
      ctx.container.read(podcastsControllerProvider).episodeStates,
      isEmpty,
    );
    final path = await podcasts.downloadEpisode(show.feedUrl, episode);
    expect(ctx.bridge.downloadCalls, 1);
    expect(path, isNotNull);
    expect(File(path!).existsSync(), isTrue);
    expect(
      ctx.container
          .read(podcastsControllerProvider)
          .episodeStates[episode.id]!['downloaded_path'],
      path,
    );
    await podcasts.setEpisodePlayed(show.feedUrl, episode.id, true);
    expect(
      ctx.container
          .read(podcastsControllerProvider)
          .episodeStates[episode.id]!['played'],
      true,
    );
    await podcasts.playEpisode(episode);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(ctx.engine.requests.last.uri, Uri.file(path).toString());
    await podcasts.unsubscribe(show.feedUrl);
    expect(await ctx.db.podcastSubscriptions(), isEmpty);
  });

  test(
    'playlists controller create, reorder, remove, export and save queue',
    () async {
      final ctx = await _container03();
      addTearDown(() async {
        ctx.container.dispose();
        await ctx.db.closeDatabase();
        if (ctx.dir.existsSync()) ctx.dir.deleteSync(recursive: true);
      });
      await ctx.db.upsertTracks([
        localTrack(id: 't1', title: 'One'),
        localTrack(id: 't2', title: 'Two'),
      ]);
      await ctx.db.toggleFavorite('t1');
      await ctx.db.upsertRadioStation(
        rust.RadioStation(
          id: 'r1',
          name: 'Radio One',
          streamUrl: 'https://radio.example.org/stream.mp3',
          countryCode: 'RU',
          tags: const [],
          codec: 'MP3',
          bitrateKbps: 128,
          regionRoute: rust.RegionRoute.auto,
          isCustom: false,
        ),
      );
      final controller = ctx.container.read(
        playlistsControllerProvider.notifier,
      );
      await controller.load();
      final id = await controller.createPlaylist('My List');
      expect(id, isNotNull);
      await ctx.db.addTrackToPlaylist(id!, 't1');
      await ctx.db.addTrackToPlaylist(id, 't2');
      final playlists = await ctx.db.playlists();
      await controller.openPlaylist(playlists.firstWhere((x) => x.id == id));
      expect(
        ctx.container.read(playlistsControllerProvider).tracks.map((t) => t.id),
        ['t1', 't2'],
      );
      await controller.moveTrack(0, 1);
      expect(
        ctx.container.read(playlistsControllerProvider).tracks.map((t) => t.id),
        ['t2', 't1'],
      );
      await controller.exportSelected('json');
      final exportedPath = ctx.container
          .read(playlistsControllerProvider)
          .exportedPath;
      expect(exportedPath, isNotNull);
      expect(File(exportedPath!).readAsStringSync(), contains('My List'));
      await controller.removeTrack('t2');
      expect(
        ctx.container.read(playlistsControllerProvider).tracks.map((t) => t.id),
        ['t1'],
      );

      await controller.exportFavorites();
      expect(
        File(p.join(ctx.dir.path, 'exports', 'favorites.m3u8')).existsSync(),
        isTrue,
      );
      await controller.exportRadioStations();
      final radioM3u = File(p.join(ctx.dir.path, 'exports', 'radio.m3u'));
      expect(
        radioM3u.readAsStringSync(),
        contains('https://radio.example.org/stream.mp3'),
      );

      // Queue -> playlist.
      final player = ctx.container.read(playerControllerProvider.notifier);
      await player.playQueue([
        PlayerQueueItem.fromCatalogTrack(localTrack(id: 't1', title: 'One')),
        PlayerQueueItem.fromCatalogTrack(localTrack(id: 't2', title: 'Two')),
      ]);
      await controller.saveQueueAsPlaylist('From Queue');
      final all = await ctx.db.playlists();
      final saved = all.firstWhere((x) => x.name == 'From Queue');
      expect(await ctx.db.playlistTrackIds(saved.id), ['t1', 't2']);
      await controller.deletePlaylist(id);
      expect((await ctx.db.playlists()).any((x) => x.id == id), isFalse);
    },
  );

  test('theme density, animations, artwork seed and settings round-trip', () {
    final compact = OmniTheme.dark(
      compactDensity: true,
      animationsEnabled: false,
      amoled: true,
    );
    expect(compact.visualDensity, VisualDensity.compact);
    expect(compact.splashFactory, NoSplash.splashFactory);
    expect(compact.scaffoldBackgroundColor, const Color(0xFF000000));

    const seed = Color(0xFF12AB34);
    final dynamicTheme = OmniTheme.dark(
      accentPreset: 'violet',
      seedOverride: seed,
    );
    expect(dynamicTheme.colorScheme.primary, seed);
    final dynamicLight = OmniTheme.light(seedOverride: seed);
    expect(dynamicLight.colorScheme.primary, seed);

    const state = AppSettingsState(
      scrobbleRulesJson: '{"rules":[]}',
      paletteFromArtwork: true,
      compactDensity: true,
      animationsEnabled: false,
      playerBackground: 'plain',
    );
    final restored = AppSettingsState.fromJson(state.toJson());
    expect(restored.scrobbleRulesJson, '{"rules":[]}');
    expect(restored.paletteFromArtwork, isTrue);
    expect(restored.compactDensity, isTrue);
    expect(restored.animationsEnabled, isFalse);
    expect(restored.playerBackground, 'plain');
  });

  test(
    'settings controller persists 0.3.0 appearance and tracker rules',
    () async {
      final ctx = await _container03();
      addTearDown(() async {
        ctx.container.dispose();
        await ctx.db.closeDatabase();
        if (ctx.dir.existsSync()) ctx.dir.deleteSync(recursive: true);
      });
      final settings = ctx.container.read(appSettingsProvider.notifier);
      await settings.load();
      await settings.setScrobbleRules(' [{"pattern":"x"}] ');
      await settings.setPaletteFromArtwork(true);
      await settings.setCompactDensity(true);
      await settings.setAnimationsEnabled(false);
      await settings.setPlayerBackground('plain');
      await settings.setPlayerBackground('bogus');
      final value = ctx.container.read(appSettingsProvider);
      expect(value.scrobbleRulesJson, '[{"pattern":"x"}]');
      expect(value.paletteFromArtwork, isTrue);
      expect(value.compactDensity, isTrue);
      expect(value.animationsEnabled, isFalse);
      expect(value.playerBackground, 'gradient');
    },
  );
}
