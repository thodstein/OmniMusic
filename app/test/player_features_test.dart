import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/audio/audio_engine.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/trackers/tracker_controller.dart';
import 'package:omnimusic/features/wave/wave_page.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';
import 'support/harness.dart';

String _readMigration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

Future<(AppDatabase, Directory)> _openDb() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-player-features-');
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
  FakeCoreBridge? bridge,
  FakeAudioEngine? engine,
  FakeSecretStore? secrets,
  FakePlatformServices? platform,
}) {
  return ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      audioEngineProvider.overrideWithValue(engine ?? FakeAudioEngine()),
      coreBridgeProvider.overrideWithValue(bridge ?? FakeCoreBridge()),
      vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
      secretStoreProvider.overrideWithValue(secrets ?? FakeSecretStore()),
      storageRootProvider.overrideWithValue(dir.path),
      platformServicesProvider.overrideWithValue(
        platform ?? FakePlatformServices(),
      ),
    ],
  );
}

class _TrackerBridge extends FakeCoreBridge {
  int nowPlayingCalls = 0;
  int scrobbleCalls = 0;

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
    nowPlayingCalls++;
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
    scrobbleCalls++;
  }
}

class _PrecacheBridge extends FakeCoreBridge {
  int planCalls = 0;
  final List<String> downloadedIds = [];

  @override
  List<rust.CanonicalTrack> planPrecache({
    required List<rust.CanonicalTrack> queue,
    required int currentIndex,
    required int lookahead,
  }) {
    planCalls++;
    final start = currentIndex + 1;
    if (start >= queue.length) return const [];
    return queue.skip(start).take(lookahead).toList();
  }

  @override
  Future<rust.DownloadOutcome> downloadTrack({
    required rust.DownloadRequest request,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    downloadedIds.add(request.track.id);
    return super.downloadTrack(
      request: request,
      mode: mode,
      socksPort: socksPort,
    );
  }
}

class _FadeAudioEngine extends FakeAudioEngine implements CrossfadeCapable {
  int fadeOutCalls = 0;

  @override
  Future<void> fadeOutForSwitch() async {
    fadeOutCalls++;
  }
}

class _CountingCatalogBridge extends FakeCoreBridge {
  int catalogCalls = 0;

  @override
  Future<rust.CatalogSearchResponse> catalogSearch({
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
    required bool includeYtm,
  }) async {
    catalogCalls++;
    return super.catalogSearch(
      query: query,
      limit: limit,
      mode: mode,
      socksPort: socksPort,
      includeYtm: includeYtm,
    );
  }
}

class _OfflineCatalogBridge extends FakeCoreBridge {
  @override
  Future<rust.CatalogSearchResponse> catalogSearch({
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
    required bool includeYtm,
  }) async {
    throw StateError('catalog offline');
  }

  @override
  Future<List<rust.CanonicalTrack>> ytmSearch({
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    throw StateError('ytm offline');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'CrossfadeEnvelope clamps 0–12 s crossfade and 5–30 ms micro-fade math',
    () {
      expect(CrossfadeEnvelope.effectiveCrossfadeMs(-1), 0);
      expect(CrossfadeEnvelope.effectiveCrossfadeMs(0), 0);
      expect(CrossfadeEnvelope.effectiveCrossfadeMs(12000), 12000);
      expect(CrossfadeEnvelope.effectiveCrossfadeMs(15000), 12000);

      expect(CrossfadeEnvelope.fadeIn(0, 1000), 0.0);
      expect(CrossfadeEnvelope.fadeIn(500, 1000), closeTo(0.5, 1e-9));
      expect(CrossfadeEnvelope.fadeIn(1000, 1000), 1.0);
      expect(CrossfadeEnvelope.fadeIn(5000, 1000), 1.0);
      expect(CrossfadeEnvelope.fadeIn(10, 0), 1.0);

      expect(CrossfadeEnvelope.fadeOut(0, 1000), 1.0);
      expect(CrossfadeEnvelope.fadeOut(500, 1000), closeTo(0.5, 1e-9));
      expect(CrossfadeEnvelope.fadeOut(1000, 1000), 0.0);
      expect(CrossfadeEnvelope.fadeOut(5000, 1000), 0.0);
      expect(CrossfadeEnvelope.fadeOut(10, 0), 0.0);

      expect(CrossfadeEnvelope.effectiveMicroFadeMs(0), 0);
      expect(CrossfadeEnvelope.effectiveMicroFadeMs(-4), 0);
      expect(CrossfadeEnvelope.effectiveMicroFadeMs(3), 5);
      expect(CrossfadeEnvelope.effectiveMicroFadeMs(15), 15);
      expect(CrossfadeEnvelope.effectiveMicroFadeMs(180), 30);

      expect(CrossfadeEnvelope.stepsFor(0), 0);
      expect(CrossfadeEnvelope.stepsFor(1000), 50);
      expect(CrossfadeEnvelope.stepsFor(30, stepMs: 5), 6);
      expect(
        CrossfadeEnvelope.stepFactor(step: 1, totalSteps: 4, fadeIn: true),
        closeTo(0.25, 1e-9),
      );
      expect(
        CrossfadeEnvelope.stepFactor(step: 4, totalSteps: 4, fadeIn: false),
        0.0,
      );
    },
  );

  test('settings persist incognito and smartAutoplay with defaults', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    const defaults = AppSettingsState();
    expect(defaults.incognito, isFalse);
    expect(defaults.smartAutoplay, isTrue);
    expect(AppSettingsState.fromJson(const {}).smartAutoplay, isTrue);

    final container = _container(db: db, dir: dir);
    addTearDown(container.dispose);
    final notifier = container.read(appSettingsProvider.notifier);
    await notifier.setIncognito(true);
    await notifier.setSmartAutoplay(false);
    expect(container.read(appSettingsProvider).incognito, isTrue);
    expect(container.read(appSettingsProvider).smartAutoplay, isFalse);
    final raw = await db.getSetting(AppSettingsController.settingsKey);
    expect(raw, isNotNull);
    expect(raw, contains('"incognito":true'));
    expect(raw, contains('"smartAutoplay":false'));

    final container2 = _container(db: db, dir: dir);
    addTearDown(container2.dispose);
    await container2.read(appSettingsProvider.notifier).load();
    final loaded = container2.read(appSettingsProvider);
    expect(loaded.incognito, isTrue);
    expect(loaded.smartAutoplay, isFalse);
  });

  test('incognito playback skips tracker calls, play history, taste and radio history', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bridge = _TrackerBridge();
    final engine = FakeAudioEngine();
    final secrets = FakeSecretStore();
    await secrets.write(TrackerSecretKeys.lastfmSessionKey, 'session-key');
    await secrets.write(TrackerSecretKeys.lastfmUsername, 'alice');
    final container = _container(
      db: db,
      dir: dir,
      bridge: bridge,
      engine: engine,
      secrets: secrets,
    );
    addTearDown(container.dispose);
    final settings = container.read(appSettingsProvider.notifier);
    await settings.setLastfmEnabled(true);
    await settings.setSmartAutoplay(false);
    await settings.setIncognito(true);

    final player = container.read(playerControllerProvider.notifier);
    await player.playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    engine.emit(engine.snapshot.copyWith(completed: true, playing: false));
    await Future<void>.delayed(const Duration(milliseconds: 60));

    expect(bridge.nowPlayingCalls, 0);
    expect(bridge.scrobbleCalls, 0);
    expect(await db.playHistory(), isEmpty);
    expect(await db.allTasteWeights(), isEmpty);
    expect(await db.radioHistory(), isEmpty);

    await player.playItem(
      PlayerQueueItem.fromRadio(
        id: 'station-inc',
        name: 'Incognito FM',
        streamUrl: 'https://radio.example.org/live',
        countryCode: 'RU',
        codec: 'MP3',
        bitrateKbps: 128,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(bridge.nowPlayingCalls, 0);
    await player.stop();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(await db.radioHistory(), isEmpty);

    // Leaving incognito records history and scrobbles again.
    await settings.setIncognito(false);
    final track = localTrack(id: 'track-2', title: 'One More Time');
    await db.upsertTracks([track]);
    await player.playItem(PlayerQueueItem.fromLocalTrack(track));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    engine.emit(engine.snapshot.copyWith(completed: true, playing: false));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(bridge.nowPlayingCalls, 1);
    expect(bridge.scrobbleCalls, 1);
    expect((await db.playHistory()).first.trackId, 'track-2');
  });

  test(
    'crossfade fade-out runs before switching tracks, not on first play',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final engine = _FadeAudioEngine();
      final container = _container(db: db, dir: dir, engine: engine);
      addTearDown(container.dispose);
      await container
          .read(appSettingsProvider.notifier)
          .setSmartAutoplay(false);
      final player = container.read(playerControllerProvider.notifier);
      final first = localTrack(id: 'a', title: 'First');
      final second = localTrack(
        id: 'b',
        title: 'Second',
        localPath: r'C:\Music\second.flac',
      );
      await player.playQueue([
        PlayerQueueItem.fromLocalTrack(first),
        PlayerQueueItem.fromLocalTrack(second),
      ]);
      expect(engine.fadeOutCalls, 0);
      await player.next();
      expect(engine.fadeOutCalls, 1);
      expect(engine.requests.length, 2);
    },
  );

  test('Smart Autoplay appends wave continuation at queue end and continues playback', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final current = localTrack(id: 'cur', title: 'Current');
    final nextTracks = [
      localTrack(id: 'n1', title: 'Next One'),
      localTrack(id: 'n2', title: 'Next Two'),
      localTrack(id: 'n3', title: 'Next Three'),
    ];
    await db.upsertTracks([current, ...nextTracks]);
    final bridge = FakeCoreBridge();
    final engine = FakeAudioEngine();
    final container = _container(
      db: db,
      dir: dir,
      bridge: bridge,
      engine: engine,
    );
    addTearDown(container.dispose);
    final player = container.read(playerControllerProvider.notifier);
    await player.playItem(PlayerQueueItem.fromLocalTrack(current));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(engine.requests.length, 1);

    engine.emit(engine.snapshot.copyWith(completed: true, playing: false));
    await Future<void>.delayed(const Duration(milliseconds: 120));

    final state = container.read(playerControllerProvider);
    expect(state.queue.length, 4);
    expect(state.queue.length - 1, lessThanOrEqualTo(20));
    expect(state.currentIndex, 1);
    expect(state.current?.id, isNot('cur'));
    expect(state.queue.skip(1).every((i) => i.context == 'autoplay'), isTrue);
    expect(engine.requests.length, 2);
    expect(state.audio.playing, isTrue);
  });

  test('Smart Autoplay stops after 3 consecutive empty attempts and skips radio queues', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bridge = _CountingCatalogBridge();
    final engine = FakeAudioEngine();
    final container = _container(
      db: db,
      dir: dir,
      bridge: bridge,
      engine: engine,
    );
    addTearDown(container.dispose);
    await container.read(appSettingsProvider.notifier).setIncognito(true);
    final player = container.read(playerControllerProvider.notifier);
    final solo = localTrack(id: 'solo', title: 'Solo');
    await player.playItem(PlayerQueueItem.fromLocalTrack(solo));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    for (var i = 0; i < 4; i++) {
      await player.next();
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    // Two seed queries per attempt (artist + artist title), three attempts max.
    expect(bridge.catalogCalls, 6);
    expect(container.read(playerControllerProvider).queue.length, 1);

    // Radio queues never autoplay; the stream just keeps playing.
    await player.playItem(
      PlayerQueueItem.fromRadio(
        id: 'radio-1',
        name: 'Radio One',
        streamUrl: 'https://radio.example.org/live',
        countryCode: 'US',
        codec: 'MP3',
        bitrateKbps: 128,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final requestsBefore = engine.requests.length;
    final catalogBefore = bridge.catalogCalls;
    engine.emit(engine.snapshot.copyWith(completed: true, playing: false));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(container.read(playerControllerProvider).queue.length, 1);
    expect(engine.requests.length, requestsBefore);
    expect(bridge.catalogCalls, catalogBefore);
  });

  test(
    'Smart Pre-cache downloads only the next 3 upcoming streamable tracks',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = _PrecacheBridge();
      final engine = FakeAudioEngine();
      final container = _container(
        db: db,
        dir: dir,
        bridge: bridge,
        engine: engine,
      );
      addTearDown(container.dispose);
      final tracks = [
        for (var i = 0; i < 5; i++)
          ytTrack(id: 'yt-$i', title: 'Track $i', videoId: 'vid0000000$i'),
      ];
      final player = container.read(playerControllerProvider.notifier);
      await player.playQueue([
        for (final track in tracks)
          PlayerQueueItem.fromCatalogTrack(track, context: 'search'),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(bridge.planCalls, greaterThanOrEqualTo(1));
      expect(bridge.downloadedIds, ['yt-1', 'yt-2', 'yt-3']);
      expect(
        Directory('${dir.path}${Platform.pathSeparator}downloads').existsSync(),
        isTrue,
      );
    },
  );

  test('track_search_cache read path honors TTL, prunes stale entries and resolves tracks', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    await db.upsertTracks([localTrack()]);
    final fresh = await db.trackSearchCache(query: 'Around');
    expect(fresh, hasLength(1));
    expect(fresh.single.artist, 'Daft Punk');
    expect(fresh.single.title, 'Around The World');

    await db.saveTrackSearchCache(
      trackKey: 'old artist|old title',
      title: 'Old Title',
      artist: 'Old Artist',
      updatedAtMs:
          DateTime.now().millisecondsSinceEpoch - kTrackSearchCacheTtlMs - 1000,
    );
    // Default TTL hides the expired row, while an explicit long TTL still sees it.
    expect(
      (await db.trackSearchCache(query: 'Old'))
          .where((e) => e.trackKey == 'old artist|old title'),
      isEmpty,
    );
    final allWithLongTtl = await db.trackSearchCache(
      ttlMs: kTrackSearchCacheTtlMs * 10,
    );
    expect(
      allWithLongTtl.any((e) => e.trackKey == 'old artist|old title'),
      isTrue,
    );
    expect(await db.pruneTrackSearchCache(), 1);
    expect(
      (await db.trackSearchCache(ttlMs: kTrackSearchCacheTtlMs * 10))
          .any((e) => e.trackKey == 'old artist|old title'),
      isFalse,
    );

    final cachedTracks = await db.searchCachedTracks(query: 'Around');
    expect(cachedTracks.map((t) => t.id), ['track-1']);
    await db.deleteTrackSearchCacheEntry('daft punk|around the world');
    expect(await db.searchCachedTracks(query: 'Around'), isEmpty);

    // Catalog search falls back to the TTL cache when providers are offline.
    await db.upsertTracks([localTrack()]);
    final bridge = _OfflineCatalogBridge();
    final engine = FakeAudioEngine();
    final container = _container(
      db: db,
      dir: dir,
      bridge: bridge,
      engine: engine,
    );
    addTearDown(container.dispose);
    container.read(playerControllerProvider);
    await engine.onSearch!('Around');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final state = container.read(playerControllerProvider);
    expect(state.queue, isNotEmpty);
    expect(state.current?.id, 'track-1');
  });

  testWidgets(
    'wave page exposes incognito/autoplay toggles and 0–12 s crossfade slider',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      await tester.pumpWidget(
        ProviderScope(
          overrides: h.overrides(),
          child: const MaterialApp(home: WavePage()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('crossfade-slider')),
        250,
      );
      await tester.pumpAndSettle();
      final slider = tester.widget<Slider>(
        find.byKey(const ValueKey('crossfade-slider')),
      );
      expect(slider.min, 0);
      expect(slider.max, 12);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(WavePage)),
      );
      expect(container.read(appSettingsProvider).incognito, isFalse);
      expect(container.read(appSettingsProvider).smartAutoplay, isTrue);

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('incognito-toggle')),
        200,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('incognito-toggle')));
      await tester.pumpAndSettle();
      expect(container.read(appSettingsProvider).incognito, isTrue);

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('autoplay-toggle')),
        200,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('autoplay-toggle')));
      await tester.pumpAndSettle();
      expect(container.read(appSettingsProvider).smartAutoplay, isFalse);

      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      final raw = await tester.runAsync(
        () => h.db.getSetting(AppSettingsController.settingsKey),
      );
      expect(raw, contains('"incognito":true'));
      expect(raw, contains('"smartAutoplay":false'));
    },
  );
}
