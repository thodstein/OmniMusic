import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/audio/audio_engine.dart';
import 'package:omnimusic/core/app_intents.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/clips/clips_controller.dart';
import 'package:omnimusic/features/dsp/dsp_controller.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/radio/radio_tools_controller.dart';
import 'package:omnimusic/features/sync/sync_controller.dart';
import 'package:omnimusic/features/tools/qr_page.dart';
import 'package:omnimusic/features/tools/tools_controller.dart';
import 'package:omnimusic/features/wave/wave_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';

String _readMigration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

Future<(AppDatabase, Directory)> _openDb() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-followup-');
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
  FakePlatformServices? platform,
  FakeSecretStore? secrets,
}) {
  final container = ProviderContainer(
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
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('migration 0003 repo covers clips, chapters, EQ presets, autoEQ cache and now-playing entries', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    await db.upsertTracks([localTrack()]);
    final clipId = await db.saveClip(
      trackId: 'track-1',
      title: 'Clip',
      sourcePath: '/video/clip.mp4',
      startMs: 1000,
      endMs: 5000,
    );
    expect((await db.clips()).single.startMs, 1000);
    await db.saveClip(
      id: clipId,
      title: 'Clip 2',
      videoUrl: 'https://x/clip',
      endMs: 9000,
    );
    expect((await db.clips()).single.endMs, 9000);
    await db.deleteClip(clipId);
    expect(await db.clips(), isEmpty);

    await db.replaceChapters('track-1', [
      (title: 'Intro', startMs: 0, endMs: 10000),
      (title: 'Verse', startMs: 10000, endMs: null),
    ]);
    final chapters = await db.chapters('track-1');
    expect(chapters.map((c) => c.title), ['Intro', 'Verse']);
    await db.replaceChapters('track-1', [
      (title: 'Only', startMs: 0, endMs: null),
    ]);
    expect((await db.chapters('track-1')).single.title, 'Only');

    await db.saveEqPreset(
      name: 'Custom',
      bandsJson: '[1,2,3]',
      outputDeviceId: 'dac',
    );
    expect((await db.eqPresets()).single.name, 'Custom');
    await db.saveEqPreset(
      name: 'Custom',
      bandsJson: '[3,2,1]',
      outputDeviceId: 'dac',
    );
    expect((await db.eqPresets()).single.bandsJson, '[3,2,1]');

    await db.saveAutoEqCache(
      modelId: 'hd600',
      name: 'HD 600',
      source: 'oratory1990',
      bandsJson: '{"bands":[]}',
    );
    expect(await db.autoEqCache('hd600'), '{"bands":[]}');
    expect(await db.autoEqCache('missing'), isNull);

    await db.addNowPlaying(title: 'Song', artist: 'Artist', source: 'icy');
    final np = await db.nowPlayingEntries();
    expect(np.single.title, 'Song');
    expect(np.single.artist, 'Artist');

    await db.saveTrackSearchCache(
      trackKey: 'artist|song',
      title: 'Song',
      artist: 'Artist',
    );
  });

  test(
    'app settings persist and eco mode skips online wave expansion',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = FakeCoreBridge();
      final container = _container(db: db, dir: dir, bridge: bridge);
      addTearDown(container.dispose);

      final settings = container.read(appSettingsProvider.notifier);
      await settings.setEcoMode(true);
      await settings.setTravelMode(true);
      await settings.setDucking(false);
      await settings.setSleepFade(5);
      await settings.setVisualizerMode('full');
      await settings.setPocketLock(true);
      await settings.setVolumeKeysMedia(true);
      expect(container.read(appSettingsProvider).lowPower, isTrue);
      expect(container.read(appSettingsProvider).sleepFadeSeconds, 5);

      final container2 = _container(db: db, dir: dir, bridge: bridge);
      addTearDown(container2.dispose);
      await container2.read(appSettingsProvider.notifier).load();
      final loaded = container2.read(appSettingsProvider);
      expect(loaded.ecoMode, isTrue);
      expect(loaded.travelMode, isTrue);
      expect(loaded.duckingEnabled, isFalse);
      expect(loaded.visualizerMode, 'full');
      expect(loaded.pocketLockEnabled, isTrue);
      expect(loaded.volumeKeysMedia, isTrue);

      // With Eco/Travel active and an empty library, WaveController must not call the network.
      await container2.read(waveControllerProvider.notifier).generate();
      final catalog = await bridge.catalogSearch(
        query: 'popular',
        limit: 1,
        mode: rust.VpnMode.directOnly,
        socksPort: null,
        includeYtm: false,
      );
      expect(catalog.tracks, isEmpty);
      expect(container2.read(waveControllerProvider).plan?.tracks, isEmpty);
      expect(container2.read(waveControllerProvider).error, isNull);
    },
  );

  test('wave analysis fills track_features from local tracks', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final wav = File(p.join(dir.path, 'tone.wav'))
      ..writeAsBytesSync([0, 1, 2, 3]);
    final track = localTrack(localPath: wav.path);
    await db.upsertTracks([track]);
    final bridge = FakeCoreBridge();
    final container = _container(db: db, dir: dir, bridge: bridge);
    addTearDown(container.dispose);
    final controller = container.read(waveControllerProvider.notifier);
    final analyzed = await controller.analyzeLocalTracks();
    expect(analyzed, 1);
    expect(bridge.analyzedPaths, [wav.path]);
    final features = (await db.trackFeatures())[track.id]!;
    expect(features.bpm, 128.0);
    expect(features.camelot, '8B');
    expect(container.read(waveControllerProvider).info, contains('1 из 1'));
  });

  test(
    'player handles ducking/smart pause, sleep fade/extend, and synced lyrics',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = FakeCoreBridge();
      final engine = FakeAudioEngine();
      final platform = FakePlatformServices();
      final container = _container(
        db: db,
        dir: dir,
        bridge: bridge,
        engine: engine,
        platform: platform,
      );
      addTearDown(container.dispose);
      final controller = container.read(playerControllerProvider.notifier);
      final track = localTrack();
      await controller.playItem(PlayerQueueItem.fromLocalTrack(track));
      expect(engine.requests, hasLength(1));
      expect(engine.snapshot.playing, isTrue);

      // Ducking: begin → factor 0.25, end → restored.
      engine.emitInterruption(
        const AudioInterruption(begin: true, duckHint: true),
      );
      await Future<void>.delayed(Duration.zero);
      expect(engine.duckFactor, 0.25);
      expect(container.read(playerControllerProvider).ducked, isTrue);
      engine.emitInterruption(const AudioInterruption(begin: false));
      await Future<void>.delayed(Duration.zero);
      expect(engine.duckFactor, 1.0);
      expect(container.read(playerControllerProvider).ducked, isFalse);

      // Smart pause: begin → pause, end → resume.
      engine.emitInterruption(const AudioInterruption(begin: true));
      await Future<void>.delayed(Duration.zero);
      expect(engine.snapshot.playing, isFalse);
      expect(
        container.read(playerControllerProvider).interruptionPaused,
        isTrue,
      );
      engine.emitInterruption(const AudioInterruption(begin: false));
      await Future<void>.delayed(Duration.zero);
      expect(engine.snapshot.playing, isTrue);
      expect(
        container.read(playerControllerProvider).interruptionPaused,
        isFalse,
      );

      // Noisy (headphone unplug) pauses but never auto-resumes on a later focus event.
      engine.emitInterruption(
        const AudioInterruption(begin: true, noisy: true),
      );
      await Future<void>.delayed(Duration.zero);
      expect(engine.snapshot.playing, isFalse);
      engine.emitInterruption(const AudioInterruption(begin: false));
      await Future<void>.delayed(Duration.zero);
      expect(engine.snapshot.playing, isFalse);
      await engine.resume();

      // Sleep timer extend via shake.
      await container.read(appSettingsProvider.notifier).setSleepFade(0);
      controller.setSleepTimer(const Duration(minutes: 10));
      final endsBefore = container
          .read(playerControllerProvider)
          .sleepEndsAtMs!;
      platform.shakeController.add(null);
      await Future<void>.delayed(Duration.zero);
      final endsAfter = container.read(playerControllerProvider).sleepEndsAtMs!;
      expect(endsAfter, greaterThan(endsBefore + 50000));
      expect(container.read(playerControllerProvider).sleepExtends, 1);
      controller.extendSleepTimer(const Duration(minutes: 5));
      expect(container.read(playerControllerProvider).sleepExtends, 2);
      controller.cancelSleepTimer();
      expect(container.read(playerControllerProvider).hasSleepTimer, isFalse);

      // Synced lyrics: cache/fetch + highlight.
      await controller.toggleLyrics();
      expect(container.read(playerControllerProvider).lyricsVisible, isTrue);
      await controller.fetchLyrics();
      expect(
        container.read(playerControllerProvider).lyrics?.lyrics?.provider,
        'lrclib',
      );
      expect(
        controller.currentLyricLine(Duration.zero)?.text,
        'Around the world',
      );
      expect(
        (await db.loadLyricsCache('daft punk|around the world'))?.lyrics?.plain,
        'Around the world',
      );
    },
  );

  test(
    'player Android Auto browse tree is paginated and custom actions work',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      await db.upsertTracks([
        localTrack(id: 't1', title: 'One'),
        localTrack(id: 't2', title: 'Two', localPath: r'C:\Music\two.flac'),
      ]);
      await db.upsertRadioStation(
        const rust.RadioStation(
          id: 'r1',
          name: 'Radio One',
          streamUrl: 'https://radio.example.org/live',
          countryCode: 'US',
          tags: ['rock'],
          codec: 'MP3',
          bitrateKbps: 128,
          regionRoute: rust.RegionRoute.proxyEu,
          isCustom: false,
        ),
      );
      final playlistId = await db.createPlaylist(
        name: 'Smart',
        isSmart: true,
        smartRulesJson: '{"limit":10}',
      );
      await db.addTrackToPlaylist(playlistId, 't1');

      final bridge = FakeCoreBridge();
      final engine = FakeAudioEngine();
      final container = _container(
        db: db,
        dir: dir,
        bridge: bridge,
        engine: engine,
      );
      addTearDown(container.dispose);
      container.read(playerControllerProvider);
      final browse = engine.browseCallback!;

      final root = await browse('root', 0, 50);
      expect(root.map((m) => m.id), [
        'omnimusic/wave',
        'omnimusic/library',
        'omnimusic/radio',
        'omnimusic/smart_playlists',
      ]);
      expect(root.every((m) => m.playable == false), isTrue);

      final page0 = await browse('omnimusic/library', 0, 1);
      expect(page0, hasLength(1));
      final page1 = await browse('omnimusic/library', 1, 1);
      expect(page1, hasLength(1));
      expect(page0.first.id, isNot(page1.first.id));

      final radio = await browse('omnimusic/radio', 0, 50);
      expect(radio.single.title, 'Radio One');
      expect(radio.single.id, 'omni:radio:r1');
      expect(radio.single.extras!['id'], 'r1');
      final smart = await browse('omnimusic/smart_playlists', 0, 50);
      expect(smart.single.title, 'Smart');
      final playlistTracks = await browse(
        'omnimusic/playlist/$playlistId',
        0,
        50,
      );
      expect(playlistTracks.single.title, 'One');

      await engine.onPlayMediaItem!(playlistTracks.single);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(playerControllerProvider).current?.title, 'One');
      final expectedId = page1.first.extras!['id'] as String;
      await engine.onPlayFromMediaId!(page1.first.id);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(playerControllerProvider).current?.id, expectedId);
      await engine.onCustomAction!('omni.like');
      await Future<void>.delayed(Duration.zero);
      await engine.onCustomAction!('omni.rewind15');
      await engine.onCustomAction!('omni.forward30');
      await engine.onCustomAction!('omni.dislike');
      await Future<void>.delayed(Duration.zero);
      await engine.onCustomAction!('omni.wave');
      await Future<void>.delayed(Duration.zero);
      expect(await db.isFavorite('t1'), isTrue);
      expect(await db.bannedWaveKeys(), contains('track:t1'));

      // Search callback resolves via catalogSearch/ytmSearch.
      bridge.searchResults = [ytTrack()];
      await engine.onSearch!('Daft Punk');
      await Future<void>.delayed(Duration.zero);
      expect(container.read(playerControllerProvider).queue, isNotEmpty);

      // Radio media-id playback resolves the saved station and logs its raw station id.
      await engine.onPlayFromMediaId!('omni:radio:r1');
      await Future<void>.delayed(Duration.zero);
      expect(container.read(playerControllerProvider).current?.id, 'radio:r1');
      expect(engine.requests.last.uri, 'https://radio.example.org/live');
      await container.read(playerControllerProvider.notifier).stop();
      await Future<void>.delayed(Duration.zero);
      expect((await db.radioHistory()).single, startsWith('r1 @'));
    },
  );

  test(
    'tools: import creates playlist/tracks, chapters, tags and QR/intents work',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = FakeCoreBridge();
      final container = _container(db: db, dir: dir, bridge: bridge);
      addTearDown(container.dispose);
      final controller = container.read(toolsControllerProvider.notifier);

      controller.parseImport(
        'Daft Punk - Around The World\nDaft Punk - One More Time',
      );
      await controller.matchImport();
      final state = container.read(toolsControllerProvider);
      expect(state.importPlaylistId, isNotNull);
      expect(state.info, contains('создан плейлист'));
      final playlistTracks = await db.playlistTrackIds(state.importPlaylistId!);
      expect(playlistTracks, ['track-1']);
      expect(
        (await db.tracksByIds(['track-1'])).single.title,
        'Around The World',
      );

      final parsed = ToolsController.parseChapters(
        '00:00 Intro\n02:30 Verse\n1:02:15 Solo',
      );
      expect(parsed, hasLength(3));
      expect(parsed.first.title, 'Intro');
      expect(parsed[1].startMs, 150000);
      expect(parsed[1].endMs, 3735000);
      expect(parsed.last.endMs, isNull);
      await controller.saveChapters('track-1', '00:00 Intro\n01:00 Main');
      expect((await db.chapters('track-1')).map((c) => c.title), [
        'Intro',
        'Main',
      ]);

      await controller.loadTags(r'C:\Music\song.flac');
      expect(
        container.read(toolsControllerProvider).tagSnapshot?['title'],
        'Around The World',
      );
      final saved = await controller.saveTags(r'C:\Music\song.flac', {
        'title': 'New Title',
        'artist': 'New Artist',
      }, coverPath: r'C:\covers\new.png');
      expect(saved, isTrue);
      expect(bridge.tagWrites.single['cover'], r'C:\covers\new.png');
      expect(
        container.read(toolsControllerProvider).tagSnapshot?['title'],
        'New Title',
      );

      final qr = QrMatrix.parse(bridge.qrEncodeJson(text: 'hello'));
      expect(qr.size, 21);
      expect(qr.modules.length, 21 * 21);
      expect(
        bridge.qrDecodeGray(gray: Uint8List(16), width: 4, height: 4),
        startsWith('omnimusic://'),
      );

      expect(
        parseOmniUri('omnimusic://play?url=https://a&title=Radio')?.runtimeType,
        OmniPlayIntent,
      );
      final search =
          parseOmniUri('omnimusic://search?q=daft') as OmniSearchIntent;
      expect(search.query, 'daft');
      final cli = parseCliArgs([
        '--play',
        'https://radio/x',
        '--next',
        '--search',
        'jazz',
      ]);
      expect(cli, hasLength(3));
      expect(cli[2], isA<OmniSearchIntent>());
    },
  );

  test('radio now-playing log, library/download, recognition and system alarms work', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bridge = FakeCoreBridge();
    final platform = FakePlatformServices();
    final secrets = FakeSecretStore();
    final engine = FakeAudioEngine();
    await secrets.write('acoustid.key', 'test-key');
    final container = _container(
      db: db,
      dir: dir,
      bridge: bridge,
      engine: engine,
      platform: platform,
      secrets: secrets,
    );
    addTearDown(container.dispose);
    final controller = container.read(radioToolsControllerProvider.notifier);
    controller.parseIcy(
      'StreamTitle=Daft Punk - Around The World',
      stationName: 'X',
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(radioToolsControllerProvider).nowPlaying, isNotEmpty);

    final added = await controller.addCurrentToLibrary();
    expect(added, isTrue);
    expect(await db.isFavorite('track-1'), isTrue);

    final downloaded = await controller.downloadCurrentTrack();
    expect(downloaded, isTrue);
    expect((await db.downloads()).single.status, 'done');

    final recognized = await controller.recognizeRecording(
      r'C:\rec\station.mp3',
    );
    expect(recognized?['title'], 'Around The World');
    expect(bridge.acoustidCalls, 1);
    expect(
      container.read(radioToolsControllerProvider).lastRecognized?['score'],
      0.92,
    );
    expect(
      (await db.nowPlayingEntries()).any((e) => e.source == 'acoustid'),
      isTrue,
    );

    await controller.saveAlarm(
      label: 'Wake',
      hour: 7,
      minute: 15,
      sourceRef: 'https://radio.example.org/live',
    );
    final alarmId = platform.scheduledAlarms.keys.single;
    expect(platform.scheduledAlarms[alarmId]?['hour'], 7);
    // Deep-link alarm firing works regardless of the current clock minute.
    final fired = await controller.fireAlarm(id: alarmId);
    expect(fired, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(engine.requests.last.uri, 'https://radio.example.org/live');
    await controller.deleteAlarm(alarmId);
    expect(platform.cancelledAlarms, contains(alarmId));
  });

  test(
    'sync LAN discovery, handoff/jam state and clips controller work',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = FakeCoreBridge();
      final engine = FakeAudioEngine();
      final container = _container(
        db: db,
        dir: dir,
        bridge: bridge,
        engine: engine,
      );
      addTearDown(container.dispose);
      final sync = container.read(syncControllerProvider.notifier);
      await sync.discoverLan();
      expect(container.read(syncControllerProvider).discoveredPeers, [
        '192.168.1.10:8765',
      ]);
      await container
          .read(playerControllerProvider.notifier)
          .playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
      await sync.handoffTo('192.168.1.20:8765');
      expect(container.read(syncControllerProvider).info, contains('Handoff'));
      expect(bridge.lanState?.trackId, 'track-1');
      expect(bridge.lanState?.queue, isNotEmpty);

      // Apply a remote state and verify the local player receives the queue.
      bridge.lanState = rust.LanPlaybackState(
        trackId: 'track-1',
        track: localTrack(),
        positionMs: BigInt.from(1000),
        isPlaying: true,
        volume: 0.6,
        queue: [localTrack()],
        updatedAtMs: 1700000000000,
        hostName: 'Peer',
        jamMode: false,
      );
      await sync.applyRemoteLan('192.168.1.20:8765');
      expect(container.read(playerControllerProvider).current?.id, 'track-1');

      final clips = container.read(clipsControllerProvider.notifier);
      expect(await clips.addClip(title: '', sourcePath: '/x.mp4'), isNull);
      final id = await clips.addClip(
        title: 'My clip',
        sourcePath: '/x/clip.mp4',
        startMs: 1000,
        endMs: 5000,
      );
      expect(id, isNotNull);
      expect(
        container.read(clipsControllerProvider).clips.single.title,
        'My clip',
      );
      await clips.deleteClip(id!);
      expect(container.read(clipsControllerProvider).clips, isEmpty);
    },
  );

  test(
    'database upserts 10k tracks and serves paginated recent queries',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final tracks = List.generate(
        10000,
        (i) => localTrack(
          id: 'bulk-$i',
          title: 'Track $i',
          localPath: 'C:\\Music\\bulk\\track-$i.flac',
        ),
      );
      final watch = Stopwatch()..start();
      await db.upsertTracks(tracks);
      final upsertMs = watch.elapsedMilliseconds;
      watch.reset();
      final recent = await db.recentTracks(limit: 500);
      final queryMs = watch.elapsedMilliseconds;
      expect(await db.countTracks(), 10000);
      expect(recent, hasLength(500));
      expect(upsertMs, lessThan(180000));
      expect(queryMs, lessThan(15000));
    },
  );

  test('player passes active VPN loopback HTTP proxy to the media backend for proxied streams', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bridge = FakeCoreBridge();
    bridge.status = rust.VpnStatus(
      state: rust.VpnState.running,
      mode: rust.VpnMode.auto,
      proxyHost: '127.0.0.1',
      proxyPort: 10809,
      nodeCount: BigInt.one,
    );
    final engine = FakeAudioEngine();
    final container = _container(
      db: db,
      dir: dir,
      bridge: bridge,
      engine: engine,
    );
    addTearDown(container.dispose);
    final controller = container.read(playerControllerProvider.notifier);
    await controller.playItem(PlayerQueueItem.fromYoutubeTrack(ytTrack()));
    expect(engine.requests.single.proxyUrl, 'http://127.0.0.1:10809');
    await controller.playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
    expect(engine.requests.last.proxyUrl, isNull);
  });

  test('DSP autoEQ cache fallback and EQ preset save work', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bridge = FakeCoreBridge();
    final container = _container(db: db, dir: dir, bridge: bridge);
    addTearDown(container.dispose);
    final controller = container.read(dspControllerProvider.notifier);
    final model = bridge.autoEqModels.single;
    await controller.selectAutoEq(model);
    expect(await db.autoEqCache('sennheiser hd 600'), isNotNull);
    await controller.saveCurrentPreset('My curve');
    expect((await db.eqPresets()).single.name, 'My curve');
    expect(jsonDecode((await db.eqPresets()).single.bandsJson), isA<List>());
  });
}
