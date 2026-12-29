import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart' show Brightness, Color, ThemeMode;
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
import 'package:omnimusic/features/podcasts/podcasts_controller.dart';
import 'package:omnimusic/features/trackers/tracker_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';

String _readMigration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

Future<(AppDatabase, Directory)> _openDb() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-0-2-');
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

class _ReleaseBridge extends FakeCoreBridge {
  bool failScrobble = false;
  int lastfmAuthCalls = 0;
  int lastfmNowPlayingCalls = 0;
  int lastfmScrobbleCalls = 0;
  int listenbrainzValidateCalls = 0;
  int listenbrainzPlayingCalls = 0;
  int listenbrainzScrobbleCalls = 0;
  int listenbrainzBatchCalls = 0;
  int batchListens = 0;
  bool failBatch = false;
  int podcastSearchCalls = 0;
  int podcastFeedCalls = 0;
  final List<String> scrobbledArtists = [];
  final List<String> scrobbledTitles = [];

  static final _show = rust.PodcastShow(
    id: 'itunes:1',
    title: 'Music History',
    author: 'Alice',
    feedUrl: 'https://feeds.example.com/music.xml',
    artworkUrl: 'https://img/art.jpg',
    description: 'Stories about music',
    episodeCount: 1,
  );

  static final _episode = rust.PodcastEpisode(
    id: 'podcast:ep-1',
    showTitle: 'Music History',
    title: 'Episode 1',
    description: 'First episode',
    audioUrl: 'https://cdn.example.com/ep1.mp3',
    durationMs: BigInt.from(1800000),
    publishedAtMs: 1727874000000,
    artworkUrl: 'https://img/art.jpg',
  );

  @override
  Future<String> lastfmAuth({
    required String apiKey,
    required String apiSecret,
    required String username,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    lastfmAuthCalls++;
    return 'session-key-1';
  }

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
    lastfmNowPlayingCalls++;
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
    if (failScrobble) throw StateError('offline');
    lastfmScrobbleCalls++;
    scrobbledArtists.add(artist);
    scrobbledTitles.add(title);
  }

  @override
  Future<String> listenbrainzValidateToken({
    required String token,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    listenbrainzValidateCalls++;
    return 'lbuser';
  }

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
    listenbrainzPlayingCalls++;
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
    if (failScrobble) throw StateError('offline');
    listenbrainzScrobbleCalls++;
  }

  @override
  Future<int> listenbrainzSubmitBatch({
    required String token,
    required String listensJson,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    if (failBatch) throw StateError('offline batch');
    listenbrainzBatchCalls++;
    final list = jsonDecode(listensJson) as List;
    batchListens += list.length;
    return list.length;
  }

  @override
  Future<String> scrobbleCleanMetadata({
    required String artist,
    required String title,
    required String rulesJson,
  }) async => jsonEncode({'artist': artist, 'title': title});

  @override
  Future<List<rust.PodcastShow>> podcastSearch({
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    podcastSearchCalls++;
    return [_show];
  }

  @override
  Future<rust.PodcastFeed> podcastFetchFeed({
    required String feedUrl,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    podcastFeedCalls++;
    return rust.PodcastFeed(show_: _show, episodes: [_episode]);
  }
}

Future<
  ({
    ProviderContainer container,
    AppDatabase db,
    Directory dir,
    _ReleaseBridge bridge,
    FakeSecretStore secrets,
    FakeAudioEngine engine,
  })
>
_asyncContainer() async {
  final (db, dir) = await _openDb();
  final bridge = _ReleaseBridge();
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

  test('scrobble eligibility follows half-duration / 4-minute rules', () {
    expect(isScrobbleEligible(playedMs: 29000, durationMs: 29000), isFalse);
    expect(isScrobbleEligible(playedMs: 149999, durationMs: 300000), isFalse);
    expect(isScrobbleEligible(playedMs: 150000, durationMs: 300000), isTrue);
    expect(
      isScrobbleEligible(playedMs: 1000, durationMs: 300000, completed: true),
      isTrue,
    );
    expect(isScrobbleEligible(playedMs: 239999, durationMs: 0), isFalse);
    expect(isScrobbleEligible(playedMs: 240000, durationMs: 0), isTrue);
    expect(
      isScrobbleEligible(playedMs: 1000, durationMs: 0, completed: true),
      isTrue,
    );
    expect(isScrobbleableKind('youtube'), isTrue);
    expect(isScrobbleableKind('local'), isTrue);
    expect(isScrobbleableKind('radio'), isFalse);
    expect(isScrobbleableKind('podcast'), isFalse);
  });

  test('theme presets and settings serialization round-trip', () {
    final cyan = OmniTheme.dark(accentPreset: 'cyan');
    expect(cyan.colorScheme.primary, const Color(0xFF22C7E8));
    expect(cyan.scaffoldBackgroundColor, const Color(0xFF000000));
    final dark = OmniTheme.dark(accentPreset: 'violet', amoled: false);
    expect(dark.scaffoldBackgroundColor, isNot(const Color(0xFF000000)));
    final light = OmniTheme.light(accentPreset: 'amber');
    expect(light.brightness, Brightness.light);
    expect(light.colorScheme.primary, const Color(0xFFFFB020));

    const state = AppSettingsState(
      themeMode: 'light',
      accentPreset: 'rose',
      scrobbleEnabled: false,
      lastfmEnabled: true,
      listenbrainzEnabled: true,
    );
    final restored = AppSettingsState.fromJson(state.toJson());
    expect(restored.themeMode, 'light');
    expect(restored.accentPreset, 'rose');
    expect(restored.scrobbleEnabled, isFalse);
    expect(restored.lastfmEnabled, isTrue);
    expect(restored.listenbrainzEnabled, isTrue);
    expect(ThemeMode.values.length, greaterThan(0));
  });

  test(
    'migration 0004 stores podcast subscriptions and offline queue works',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      await db.savePodcastSubscription(
        feedUrl: 'https://feeds.example.com/music.xml',
        title: 'Music History',
        author: 'Alice',
        artworkUrl: 'https://img/art.jpg',
        description: 'Stories',
      );
      // Upsert keeps one row and updates metadata.
      await db.savePodcastSubscription(
        feedUrl: 'https://feeds.example.com/music.xml',
        title: 'Music History 2',
        author: 'Alice',
      );
      final subs = await db.podcastSubscriptions();
      expect(subs.length, 1);
      expect(subs.single['title'], 'Music History 2');
      expect(subs.single['feed_url'], 'https://feeds.example.com/music.xml');
      // No episode audio URL columns exist in persisted schema.
      final cols = await db.selectRows(
        'PRAGMA table_info(podcast_subscriptions)',
      );
      final names = cols.map((r) => r.read<String>('name')).toList();
      expect(
        names.any((n) => n.contains('audio') || n.contains('stream_url')),
        isFalse,
      );
      await db.touchPodcastSubscription('https://feeds.example.com/music.xml');
      expect(
        (await db.podcastSubscriptions()).single['last_checked_at_ms'],
        isNotNull,
      );
      await db.deletePodcastSubscription('https://feeds.example.com/music.xml');
      expect(await db.podcastSubscriptions(), isEmpty);

      await db.enqueueUniqueOfflineAction(
        'scrobble.lastfm',
        '{"artist":"A","title":"B"}',
      );
      await db.enqueueUniqueOfflineAction(
        'scrobble.lastfm',
        '{"artist":"A","title":"B"}',
      );
      expect(await db.offlineQueueCount(), 1);
      final pending = await db.pendingOfflineActions();
      expect(pending.single['action_type'], 'scrobble.lastfm');
      await db.markOfflineAction(pending.single['id'] as int, status: 'done');
      expect(await db.offlineQueueCount(), 0);
    },
  );

  test(
    'tracker controller authenticates, scrobbles, queues offline and flushes',
    () async {
      final ctx = await _asyncContainer();
      addTearDown(() async {
        ctx.container.dispose();
        await ctx.db.closeDatabase();
        if (ctx.dir.existsSync()) ctx.dir.deleteSync(recursive: true);
      });
      await ctx.container.read(appSettingsProvider.notifier).load();
      final tracker = ctx.container.read(trackerControllerProvider.notifier);

      await tracker.configureListenbrainz('lb-token');
      expect(ctx.bridge.listenbrainzValidateCalls, 1);
      expect(
        ctx.secrets.values[TrackerSecretKeys.listenbrainzToken],
        'lb-token',
      );
      expect(
        ctx.container.read(appSettingsProvider).listenbrainzEnabled,
        isTrue,
      );
      expect(
        ctx.container.read(trackerControllerProvider).listenbrainzUsername,
        'lbuser',
      );

      await tracker.configureLastfm(
        apiKey: 'api-key',
        apiSecret: 'api-secret',
        username: 'alice',
        password: 'pw',
      );
      expect(ctx.bridge.lastfmAuthCalls, 1);
      expect(
        ctx.secrets.values[TrackerSecretKeys.lastfmSessionKey],
        'session-key-1',
      );
      expect(ctx.container.read(appSettingsProvider).lastfmEnabled, isTrue);

      await tracker.onTrackStarted(
        kind: 'youtube',
        title: 'One More Time',
        artists: const ['Daft Punk'],
        album: 'Discovery',
        durationMs: 320000,
      );
      expect(ctx.bridge.lastfmNowPlayingCalls, 1);
      expect(ctx.bridge.listenbrainzPlayingCalls, 1);

      // Short playback is not scrobbled.
      await tracker.onTrackFinished(
        kind: 'youtube',
        title: 'One More Time',
        artists: const ['Daft Punk'],
        album: 'Discovery',
        startedAtMs: 1700000000000,
        playedMs: 10000,
        durationMs: 320000,
        completed: false,
      );
      expect(ctx.bridge.lastfmScrobbleCalls, 0);

      await tracker.onTrackFinished(
        kind: 'local',
        title: 'One More Time',
        artists: const ['Daft Punk'],
        album: 'Discovery',
        startedAtMs: 1700000000000,
        playedMs: 200000,
        durationMs: 320000,
        completed: false,
      );
      expect(ctx.bridge.lastfmScrobbleCalls, 1);
      expect(ctx.bridge.listenbrainzScrobbleCalls, 1);
      expect(ctx.bridge.scrobbledArtists.single, 'Daft Punk');

      // Radio/podcast sessions are ignored.
      await tracker.onTrackFinished(
        kind: 'radio',
        title: 'Radio Song',
        artists: const ['Artist'],
        startedAtMs: 1700000000000,
        playedMs: 200000,
        durationMs: 200000,
        completed: true,
      );
      expect(ctx.bridge.lastfmScrobbleCalls, 1);

      // Offline failure queues both providers, then flush sends them.
      ctx.bridge.failScrobble = true;
      await tracker.onTrackFinished(
        kind: 'catalog',
        title: 'Digital Love',
        artists: const ['Daft Punk'],
        album: 'Discovery',
        startedAtMs: 1700000100000,
        playedMs: 250000,
        durationMs: 300000,
        completed: false,
      );
      expect(await ctx.db.offlineQueueCount(), 2);
      final pending = await ctx.db.pendingOfflineActions();
      expect(pending.map((e) => e['action_type']).toSet(), {
        kScrobbleLastfmAction,
        kScrobbleListenbrainzAction,
      });

      ctx.bridge.failScrobble = false;
      await tracker.flushQueue();
      expect(await ctx.db.offlineQueueCount(), 0);
      expect(ctx.bridge.lastfmScrobbleCalls, 2);
      // ListenBrainz pending listens are flushed as one import batch.
      expect(ctx.bridge.listenbrainzBatchCalls, 1);
      expect(ctx.bridge.batchListens, 1);
      expect(ctx.bridge.listenbrainzScrobbleCalls, 1);
      expect(ctx.container.read(trackerControllerProvider).pendingCount, 0);

      await tracker.disconnectLastfm();
      expect(
        ctx.container.read(trackerControllerProvider).lastfmConfigured,
        isFalse,
      );
      await tracker.disconnectListenbrainz();
      expect(
        ctx.container.read(trackerControllerProvider).listenbrainzConfigured,
        isFalse,
      );
    },
  );

  test(
    'podcasts controller searches, subscribes, loads feed and plays episode',
    () async {
      final ctx = await _asyncContainer();
      addTearDown(() async {
        ctx.container.dispose();
        await ctx.db.closeDatabase();
        if (ctx.dir.existsSync()) ctx.dir.deleteSync(recursive: true);
      });
      final podcasts = ctx.container.read(podcastsControllerProvider.notifier);
      await podcasts.loadSubscriptions();
      expect(
        ctx.container.read(podcastsControllerProvider).subscriptions,
        isEmpty,
      );

      await podcasts.search('music');
      expect(ctx.bridge.podcastSearchCalls, 1);
      final results = ctx.container.read(podcastsControllerProvider).results;
      expect(results.single.title, 'Music History');

      await podcasts.subscribe(results.single);
      expect(
        (await ctx.db.podcastSubscriptions()).single['title'],
        'Music History',
      );

      await podcasts.openFeed(results.single.feedUrl);
      expect(ctx.bridge.podcastFeedCalls, 1);
      final feed = ctx.container.read(podcastsControllerProvider).feed;
      expect(feed, isNotNull);
      expect(feed!.episodes.single.title, 'Episode 1');

      await podcasts.playEpisode(feed.episodes.single);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final player = ctx.container.read(playerControllerProvider);
      expect(player.current?.kind, PlaybackKind.podcast);
      expect(player.current?.radioUrl, 'https://cdn.example.com/ep1.mp3');
      expect(ctx.engine.requests.last.uri, 'https://cdn.example.com/ep1.mp3');

      await podcasts.unsubscribe(results.single.feedUrl);
      expect(await ctx.db.podcastSubscriptions(), isEmpty);
    },
  );

  test(
    'settings controller persists theme, accent and scrobble switches',
    () async {
      final ctx = await _asyncContainer();
      addTearDown(() async {
        ctx.container.dispose();
        await ctx.db.closeDatabase();
        if (ctx.dir.existsSync()) ctx.dir.deleteSync(recursive: true);
      });
      final settings = ctx.container.read(appSettingsProvider.notifier);
      await settings.load();
      await settings.setThemeMode('light');
      await settings.setAccentPreset('emerald');
      await settings.setScrobbleEnabled(false);
      await settings.setThemeMode('bogus');
      await settings.setAccentPreset('bogus');
      final state = ctx.container.read(appSettingsProvider);
      expect(state.themeMode, 'amoled');
      expect(state.accentPreset, 'violet');
      expect(state.scrobbleEnabled, isFalse);
      final raw = await ctx.db.getSetting('app.settings');
      expect(raw, contains('"themeMode":"amoled"'));
    },
  );
}
