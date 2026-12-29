import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/downloads/downloads_controller.dart';
import 'package:omnimusic/features/dsp/dsp_controller.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/radio/radio_tools_controller.dart';
import 'package:omnimusic/features/sync/sync_controller.dart';
import 'package:omnimusic/features/tools/tools_controller.dart';
import 'package:omnimusic/features/wave/wave_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;
import 'package:path/path.dart' as p;

import 'support/fakes.dart';

String _readMigration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

Future<(AppDatabase, Directory)> _openDb() async {
  final dir = Directory.systemTemp.createTempSync('omnimusic-sprint27-');
  final migrations = parseMigrations({
    '0001_initial.sql': _readMigration('0001_initial.sql'),
    '0002_sprints_2_7.sql': _readMigration('0002_sprints_2_7.sql'),
  });
  final (db, report) = await AppDatabase.open(
    p.join(dir.path, 'omnimusic.sqlite'),
    migrations,
    backupDir: p.join(dir.path, 'backups'),
  );
  expect(report.toVersion, 2);
  return (db, dir);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('migration 0002 upgrades v1 DB with backup and repo covers Sprint 2-7 tables', () async {
    final dir = Directory.systemTemp.createTempSync('omnimusic-db-0002-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final dbPath = p.join(dir.path, 'omnimusic.sqlite');
    final backupDir = p.join(dir.path, 'backups');
    final v1 = parseMigrations({
      '0001_initial.sql': _readMigration('0001_initial.sql'),
    });
    final (oldDb, _) = await AppDatabase.open(dbPath, v1, backupDir: backupDir);
    await oldDb.closeDatabase();

    final v2 = parseMigrations({
      '0001_initial.sql': _readMigration('0001_initial.sql'),
      '0002_sprints_2_7.sql': _readMigration('0002_sprints_2_7.sql'),
    });
    final (db, report) = await AppDatabase.open(
      dbPath,
      v2,
      backupDir: backupDir,
    );
    expect(report.fromVersion, 1);
    expect(report.toVersion, 2);
    expect(report.applied, ['0002_sprints_2_7.sql']);
    expect(report.backupPath, isNotNull);
    expect(File(report.backupPath!).existsSync(), isTrue);
    final version = await db.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.first, 2);

    await db.upsertTracks([
      localTrack(id: 't1'),
      localTrack(id: 't2', title: 'One More Time'),
    ]);

    await db.setSetting('dsp.config', '{"targetLufs":-14}');
    expect(await db.getSetting('dsp.config'), '{"targetLufs":-14}');

    final playlistId = await db.createPlaylist(
      name: 'Favorites',
      isSmart: true,
      smartRulesJson: '{"limit":10}',
    );
    await db.addTrackToPlaylist(playlistId, 't1');
    await db.addTrackToPlaylist(playlistId, 't1');
    await db.addTrackToPlaylist(playlistId, 't2');
    expect(await db.playlistTrackIds(playlistId), ['t1', 't2']);
    final playlists = await db.playlists();
    expect(playlists.single.isSmart, isTrue);
    expect(playlists.single.smartRulesJson, '{"limit":10}');

    expect(await db.toggleFavorite('t1'), isTrue);
    expect(await db.isFavorite('t1'), isTrue);
    expect(await db.favoriteTrackIds(), ['t1']);
    expect(await db.toggleFavorite('t1'), isFalse);
    expect((await db.tracksByIds(['t1'])).single.id, 't1');

    await db.recordPlayEvent(
      rust.PlaybackHistoryEvent(
        trackId: 't1',
        startedAtMs: 1000,
        msPlayed: BigInt.from(5000),
        completed: true,
        skippedEarly: false,
        context: 'library',
      ),
    );
    await db.recordPlayEvent(
      rust.PlaybackHistoryEvent(
        trackId: 'missing-track',
        startedAtMs: 2000,
        msPlayed: BigInt.from(2000),
        completed: false,
        skippedEarly: true,
        context: 'radio',
      ),
    );
    final history = await db.playHistory();
    expect(history, hasLength(2));
    expect(history.first.trackId, '');

    await db.saveTasteWeights('evening', {
      'artist:daft punk': 2.5,
      'track:t1': 1.0,
    });
    expect(
      (await db.tasteWeightsForBucket('evening'))['artist:daft punk'],
      2.5,
    );
    expect((await db.allTasteWeights())['track:t1'], 1.0);

    await db.addBan('artist', 'Daft Punk', reason: 'test');
    expect(await db.bannedWaveKeys(), ['artist:Daft Punk']);
    expect((await db.banSummary()).single, contains('Daft Punk'));
    await db.removeBan('artist', 'Daft Punk');
    expect(await db.bannedWaveKeys(), isEmpty);

    await db.savePosition('t1', 120000, 1500000);
    final position = await db.getPosition('t1');
    expect(position?.positionMs, 120000);
    expect(position?.durationMs, 1500000);

    final lyricsPayload = rust.LyricsPayload(
      provider: 'lrclib',
      plain: 'line one',
      synced: [
        rust.LyricsLine(timestampMs: BigInt.from(1500), text: 'line one'),
      ],
      language: 'en',
    );
    await db.saveLyricsCache(
      trackKey: 'daft|around',
      trackId: 't1',
      title: 'Around',
      artist: 'Daft',
      payload: lyricsPayload,
    );
    await db.saveLyricsTranslation(
      trackKey: 'daft|around',
      targetLanguage: 'ru',
      provider: 'translate',
      lines: [rust.LyricsLine(timestampMs: BigInt.from(1500), text: 'строка')],
    );
    final cachedLyrics = await db.loadLyricsCache(
      'daft|around',
      translateTo: 'ru',
    );
    expect(cachedLyrics?.lyrics?.provider, 'lrclib');
    expect(cachedLyrics?.lyrics?.synced.single.timestampMs, BigInt.from(1500));
    expect(cachedLyrics?.translation?.language, 'ru');
    expect(cachedLyrics?.translation?.synced.single.text, 'строка');

    await db.saveChordCache(
      trackKey: 'daft|around',
      title: 'Around',
      artist: 'Daft',
      originalKey: 'Am',
      content: 'Am F C G',
      format: 'text',
      source: 'amdm',
    );
    expect((await db.getChordCache('daft|around'))?.originalKey, 'Am');

    final downloadId = await db.insertDownload(
      trackId: 't1',
      title: 'Around',
      artists: const ['Daft'],
      sourceId: 'deezer',
      format: 'flac',
    );
    await db.updateDownload(
      downloadId,
      status: 'done',
      progressBytes: 100,
      totalBytes: 100,
      outputPath: '/tmp/a.flac',
    );
    final downloads = await db.downloads();
    expect(downloads.single.status, 'done');
    expect(downloads.single.outputPath, '/tmp/a.flac');
    await db.deleteDownload(downloadId);
    expect(await db.downloads(), isEmpty);

    final historyId = await db.startRadioHistory('rb-1');
    await db.finishRadioHistory(historyId, recordingPath: '/tmp/rec.mp3');
    expect((await db.radioHistory()).single, contains('rec.mp3'));
    await db.addNowPlaying(
      title: 'Around',
      artist: 'Daft',
      metadata: const {'icy': true},
    );
    expect((await db.nowPlayingLog()).single, contains('Around'));

    final alarmId = await db.saveAlarm(
      label: 'Wake',
      hour: 7,
      minute: 30,
      sourceType: 'radio',
      sourceRef: 'https://stream.example.org/live',
    );
    await db.markAlarmFired(alarmId, '2026-12-29');
    final alarm = (await db.alarms()).single;
    expect(alarm.lastFiredDate, '2026-12-29');
    expect(alarm.sourceRef, 'https://stream.example.org/live');
    await db.deleteAlarm(alarmId);
    expect(await db.alarms(), isEmpty);

    await db.saveDspProfile(
      const DbDspProfile(
        deviceId: 'usb-dac',
        presetId: 'flat',
        autoEqModel: 'hd600',
        replayGainTargetLufs: -14,
        drcEnabled: true,
        crossfadeMs: 1200,
        bitPerfect: true,
      ),
    );
    final profile = await db.dspProfile('usb-dac');
    expect(profile?.autoEqModel, 'hd600');
    expect(profile?.bitPerfect, isTrue);

    await db.saveImportJob(
      source: 'text',
      input: 'A - B',
      status: 'done',
      total: 1,
      matched: 1,
      reportJson: '{}',
    );

    await db.saveFeatures('t1', bpm: 123, camelot: '8B', energy: 0.7);
    expect((await db.trackFeatures())['t1']?.bpm, 123);

    await db.upsertSyncDocument(
      'settings',
      'theme',
      '{"value":"dark"}',
      updatedAtMs: 5,
    );
    expect((await db.syncDocuments()).single.entityId, 'theme');
    await db.addSyncPeer('laptop', address: 'http://127.0.0.1:8765');

    await db.addTrackedArtist('Daft Punk');
    expect(await db.trackedArtists(), ['Daft Punk']);
    await db.saveReleaseReleases(const [
      rust.ArtistRelease(
        artist: 'Daft Punk',
        title: 'Album',
        album: 'Album',
        releaseDate: '2024-01-01',
        coverUrl: null,
        sourceId: 'deezer',
        remoteId: '42',
      ),
    ], 'daft punk');
    final radar = await db.releaseRadar();
    expect(radar.single['id'], 'deezer:42');
    expect(radar.single['title'], 'Album');

    const station = rust.RadioStation(
      id: 'custom-one',
      name: 'Custom One',
      streamUrl: 'https://radio.example.org/stream',
      countryCode: 'RU',
      tags: ['rock'],
      codec: 'MP3',
      bitrateKbps: 128,
      regionRoute: rust.RegionRoute.directRf,
      isCustom: true,
    );
    await db.upsertRadioStation(station);
    expect((await db.savedRadioStations()).single.name, 'Custom One');
    await db.toggleRadioFavorite('custom-one');
    expect(await db.favoriteRadioIds(), ['custom-one']);
    await db.saveRadioRecording(
      stationId: 'custom-one',
      path: '/tmp/recording.ts',
      startedAtMs: 1000,
      endedAtMs: 2000,
      sizeBytes: 4096,
    );
    await db.deleteCustomRadio('custom-one');
    expect(await db.savedRadioStations(), isEmpty);

    await db.enqueueUniqueOfflineAction('favorite', '{"track":"t1"}');
    await db.enqueueUniqueOfflineAction('favorite', '{"track":"t1"}');
    expect(await db.offlineQueueCount(), 1);
    final pending = await db.pendingOfflineActions();
    expect(pending.single['action_type'], 'favorite');
    await db.markOfflineAction(
      pending.single['id'] as int,
      status: 'failed',
      error: 'offline',
      retryDelayMs: 60000,
    );
    expect(await db.offlineQueueCount(), 0);

    await db.closeDatabase();
  });

  test('DSP controller builds filter, applies to engine, saves profile and reloads config', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bridge = FakeCoreBridge();
    final engine = FakeAudioEngine();
    final vpnSecrets = FakeVpnSecretStore();
    final secrets = FakeSecretStore();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioEngineProvider.overrideWithValue(engine),
        coreBridgeProvider.overrideWithValue(bridge),
        vpnSecretStoreProvider.overrideWithValue(vpnSecrets),
        secretStoreProvider.overrideWithValue(secrets),
        storageRootProvider.overrideWithValue(dir.path),
      ],
    );
    addTearDown(container.dispose);

    final controller = container.read(dspControllerProvider.notifier);
    expect(container.read(dspControllerProvider).filter, contains('loudnorm'));
    controller.applyPreset(dspPresets[1].bands);
    expect(container.read(dspControllerProvider).filter, contains('equalizer'));
    expect(container.read(dspControllerProvider).applied, isFalse);

    final updated = container
        .read(dspControllerProvider)
        .config
        .copyDsp(outputDeviceId: 'usb-dac', crossfadeMs: 900);
    controller.update(updated);
    await controller.apply();
    expect(engine.appliedDsp?.outputDeviceId, 'usb-dac');
    expect(engine.appliedFilter, contains('equalizer'));
    expect(container.read(dspControllerProvider).applied, isTrue);
    expect(await db.getSetting('dsp.config'), isNotNull);
    expect((await db.dspProfile('usb-dac'))?.crossfadeMs, 900);

    final results = controller.searchAutoEq('sennheiser');
    expect(results.single.modelId, 'sennheiser hd 600');
    await controller.selectAutoEq(results.single);
    expect(
      container.read(dspControllerProvider).config.autoEqModel,
      'sennheiser hd 600',
    );
    expect(container.read(dspControllerProvider).config.preampDb, -6.2);
    expect(
      container.read(dspControllerProvider).config.autoEqBands,
      hasLength(2),
    );
    expect(engine.appliedDsp?.autoEqModel, 'sennheiser hd 600');

    final json = dspConfigToJson(container.read(dspControllerProvider).config);
    expect(json['autoEqBands'], hasLength(2));
    final roundtrip = dspConfigFromJson(
      jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
      bridge.dspDefaultConfig(),
    );
    expect(roundtrip.autoEqModel, 'sennheiser hd 600');
    expect(roundtrip.outputDeviceId, 'usb-dac');

    final engine2 = FakeAudioEngine();
    final container2 = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioEngineProvider.overrideWithValue(engine2),
        coreBridgeProvider.overrideWithValue(FakeCoreBridge()),
        vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
        secretStoreProvider.overrideWithValue(FakeSecretStore()),
        storageRootProvider.overrideWithValue(dir.path),
      ],
    );
    addTearDown(container2.dispose);
    await container2
        .read(dspControllerProvider.notifier)
        .load(applyToEngine: true);
    expect(
      container2.read(dspControllerProvider).config.autoEqModel,
      'sennheiser hd 600',
    );
    expect(engine2.appliedDsp?.autoEqModel, 'sennheiser hd 600');

    controller.clearAutoEq();
    expect(container.read(dspControllerProvider).config.autoEqModel, isNull);
  });

  test('Wave controller generates plans with bans, weights, wrapped, smart playlists and release radar', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    await db.upsertTracks([
      localTrack(id: 't1'),
      localTrack(id: 't2', title: 'One More Time'),
    ]);
    final bridge = FakeCoreBridge();
    final engine = FakeAudioEngine();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioEngineProvider.overrideWithValue(engine),
        coreBridgeProvider.overrideWithValue(bridge),
        vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
        secretStoreProvider.overrideWithValue(FakeSecretStore()),
        storageRootProvider.overrideWithValue(dir.path),
      ],
    );
    addTearDown(container.dispose);

    final controller = container.read(waveControllerProvider.notifier);
    await controller.refresh();
    expect(container.read(waveControllerProvider).candidates, hasLength(2));
    await controller.generate();
    expect(container.read(waveControllerProvider).plan?.tracks, hasLength(2));

    await controller.adjustWeight('artist:daft punk', 1.5);
    expect(
      container.read(waveControllerProvider).weights['artist:daft punk'],
      1.5,
    );
    expect((await db.allTasteWeights())['artist:daft punk'], 1.5);

    await controller.ban('artist', 'Daft Punk', reason: 'skip');
    expect(container.read(waveControllerProvider).bans, ['artist:Daft Punk']);
    await controller.generate();
    expect(container.read(waveControllerProvider).plan?.tracks, isEmpty);
    await controller.unban('artist:Daft Punk');
    await controller.generate();
    expect(container.read(waveControllerProvider).plan?.tracks, hasLength(2));

    final beforeAutomix = container.read(waveControllerProvider).plan!.tracks;
    await controller.harmonicAutomix();
    final automix = container.read(waveControllerProvider).plan!;
    expect(automix.tracks.first.id, beforeAutomix.last.id);
    expect(automix.tracks.last.id, beforeAutomix.first.id);
    expect(automix.reason, contains('harmonic automix'));

    controller.playWave();
    await Future<void>.delayed(Duration.zero);
    expect(engine.requests, hasLength(1));
    expect(container.read(playerControllerProvider).queue, hasLength(2));

    await controller.createPlaylist(
      'Lossless only',
      '',
      isSmart: true,
      rulesJson: '{"only_lossless":true,"limit":10}',
    );
    final playlist = container.read(waveControllerProvider).playlists.single;
    await controller.runSmartPlaylist(playlist);
    expect(
      container.read(waveControllerProvider).smartResults[playlist.id],
      hasLength(2),
    );
    await controller.deletePlaylist(playlist.id);
    expect(container.read(waveControllerProvider).playlists, isEmpty);

    await controller.trackArtist('Daft Punk');
    expect(container.read(waveControllerProvider).trackedArtists, [
      'Daft Punk',
    ]);
    await controller.checkReleases();
    expect(container.read(waveControllerProvider).radar, hasLength(1));
    expect(
      container.read(waveControllerProvider).radar.single['title'],
      contains('Random Access'),
    );

    await controller.computeWrapped(days: 30);
    expect(container.read(waveControllerProvider).wrapped?.playCount, 0);

    await controller.saveFeature('t1', bpm: 123, key: '8B', energy: 0.8);
    expect((await db.trackFeatures())['t1']?.camelot, '8B');
    expect(
      WaveController.buildRulesJson(
        artist: 'Daft',
        onlyLossless: true,
        minBpm: 120,
        limit: 20,
      ),
      contains('"only_lossless":true'),
    );
  });

  test(
    'Tools controller caches lyrics, parses LRC/chords and matches imports',
    () async {
      final (db, dir) = await _openDb();
      addTearDown(() async {
        await db.closeDatabase();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final bridge = FakeCoreBridge()..lyricsResults = [ytTrack()];
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          audioEngineProvider.overrideWithValue(FakeAudioEngine()),
          coreBridgeProvider.overrideWithValue(bridge),
          vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
          secretStoreProvider.overrideWithValue(FakeSecretStore()),
          storageRootProvider.overrideWithValue(dir.path),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(toolsControllerProvider.notifier);

      await controller.searchLyrics('Daft Punk');
      expect(
        container.read(toolsControllerProvider).lyricsResults,
        hasLength(1),
      );
      await controller.fetchLyrics(ytTrack());
      expect(
        container.read(toolsControllerProvider).lyricsBundle?.lyrics?.provider,
        'lrclib',
      );
      expect(container.read(toolsControllerProvider).info, 'Провайдер: lrclib');
      expect(
        (await db.loadLyricsCache('daft punk|around the world'))?.lyrics?.plain,
        'Around the world',
      );
      await controller.fetchLyrics(ytTrack());
      expect(container.read(toolsControllerProvider).info, 'Из кэша');
      expect(bridge.lyricsFetchCalls, 1);

      controller.parseLrc('[00:12.50] Hello\n[01:02.00] World');
      final lines = container.read(toolsControllerProvider).lyricsText;
      expect(lines, hasLength(2));
      expect(lines.first.timestampMs, BigInt.from(12500));
      expect(lines.last.text, 'World');

      await controller.fetchChords('Daft Punk Around');
      expect(
        container.read(toolsControllerProvider).chordSheet?.source,
        'amdm',
      );
      expect(await db.getChordCache('daft punk around'), isNotNull);
      controller.transposeChords(1);
      expect(
        container.read(toolsControllerProvider).chordSheet?.content,
        contains('transposed 1'),
      );
      controller.parseChords('Am F C G');
      expect(
        container.read(toolsControllerProvider).chordSheet?.source,
        'manual',
      );

      controller.parseImport(
        'Daft Punk - Around The World\nDaft Punk - One More Time',
      );
      expect(
        container.read(toolsControllerProvider).importParsed?.entries,
        hasLength(2),
      );
      await controller.matchImport();
      expect(container.read(toolsControllerProvider).importReport?.matched, 1);
      expect(container.read(toolsControllerProvider).importReport?.total, 2);

      await controller.resolveDeepLink('https://music.yandex.ru/album/123');
      expect(
        container.read(toolsControllerProvider).deepLink?.service,
        'yandex',
      );
      await controller.resolveDeepLink('https://unknown.example.org/x');
      expect(
        container.read(toolsControllerProvider).error,
        contains('не распознана'),
      );
    },
  );

  test('Sync controller handles auth secrets, zero-knowledge push/pull, backup and LAN', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bridge = FakeCoreBridge()
      ..remoteSnapshot = const rust.EncryptedSnapshot(
        version: 1,
        nonceHex: '00',
        ciphertextBase64: 'remote:snapshot',
        createdAtMs: 1700000000000,
        deviceId: 'peer',
      );
    final engine = FakeAudioEngine();
    final secrets = FakeSecretStore();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioEngineProvider.overrideWithValue(engine),
        coreBridgeProvider.overrideWithValue(bridge),
        vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
        secretStoreProvider.overrideWithValue(secrets),
        storageRootProvider.overrideWithValue(dir.path),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(syncControllerProvider.notifier);

    expect(
      await controller.register('http://sync.local:8787', 'alice', 'pw'),
      isTrue,
    );
    expect(secrets.values['sync.password'], 'pw');
    final session = await controller.login(
      'http://sync.local:8787',
      'alice',
      'pw',
    );
    expect(session?.token, 'tok-123');
    expect(container.read(syncControllerProvider).session?.username, 'alice');

    await controller.push('http://sync.local:8787', 'alice', 'pw');
    expect(bridge.pushedSnapshots, hasLength(1));
    expect(
      container.read(syncControllerProvider).snapshot?.ciphertextBase64,
      isNotEmpty,
    );

    await controller.pull('http://sync.local:8787', 'alice', 'pw');
    final docs = await db.syncDocuments();
    expect(docs.single.entityId, 'theme');
    expect(docs.single.payloadJson, '{"value":"dark"}');

    await controller.webdavPut(
      'https://dav.example.org/sync.json',
      'u',
      'p',
      'alice',
      'pw',
    );
    expect(bridge.webdavPushed, hasLength(1));
    await controller.webdavGet(
      'https://dav.example.org/sync.json',
      'u',
      'p',
      'alice',
      'pw',
    );
    await controller.githubGet('tok', 'owner/repo', 'sync.json', 'alice', 'pw');
    await controller.githubPut(
      'tok',
      'owner/repo',
      'sync.json',
      'm',
      null,
      'alice',
      'pw',
    );

    controller.encryptBackup('secret', 'payload');
    expect(
      container.read(syncControllerProvider).backupEnvelope,
      startsWith('ENC:secret:'),
    );
    controller.decryptBackup(
      'wrong',
      container.read(syncControllerProvider).backupEnvelope,
    );
    expect(
      container.read(syncControllerProvider).error,
      contains('Расшифровка'),
    );
    controller.decryptBackup(
      'secret',
      container.read(syncControllerProvider).backupEnvelope,
    );
    expect(container.read(syncControllerProvider).error, isNull);
    expect(
      container.read(syncControllerProvider).backupPlain,
      'decrypted-payload',
    );

    await controller.lanStart(8765, 'Desktop');
    expect(bridge.lanRunning, isTrue);
    expect(
      container.read(syncControllerProvider).lanState?.hostName,
      'Desktop',
    );
    await controller.lanGet('http://127.0.0.1:8765');
    await controller.lanPing('http://127.0.0.1:8765');
    expect(
      container.read(syncControllerProvider).clock?.rttMs,
      BigInt.from(12),
    );
    controller.lanStop();
    expect(bridge.lanRunning, isFalse);
  });

  test('Player resumes long tracks, manages sleep timer, completes history and tallies taste', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bridge = FakeCoreBridge();
    final engine = FakeAudioEngine();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioEngineProvider.overrideWithValue(engine),
        coreBridgeProvider.overrideWithValue(bridge),
        vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
        secretStoreProvider.overrideWithValue(FakeSecretStore()),
        storageRootProvider.overrideWithValue(dir.path),
      ],
    );
    addTearDown(container.dispose);
    final player = container.read(playerControllerProvider.notifier);
    final longTrack = localTrack(id: 'long-1', durationMs: 1500000);
    await db.upsertTracks([longTrack]);
    await db.savePosition('long-1', 120000, 1500000);
    await player.playItem(PlayerQueueItem.fromLocalTrack(longTrack));
    await Future<void>.delayed(Duration.zero);
    expect(
      engine.requests.single.startPosition,
      const Duration(milliseconds: 120000),
    );

    player.setSleepTimer(const Duration(minutes: 15));
    expect(container.read(playerControllerProvider).sleepEndsAtMs, isNotNull);
    player.setSleepTimer(const Duration(minutes: 5), afterCurrentTrack: true);
    expect(container.read(playerControllerProvider).sleepAfterTrack, isTrue);
    player.cancelSleepTimer();
    expect(container.read(playerControllerProvider).hasSleepTimer, isFalse);

    engine.emit(
      engine.snapshot.copyWith(
        completed: true,
        playing: false,
        position: const Duration(seconds: 20),
        duration: const Duration(seconds: 20),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final history = await db.playHistory();
    expect(history, isNotEmpty);
    expect(history.first.trackId, 'long-1');
    expect(history.first.completed, isTrue);
    final weights = await db.allTasteWeights();
    expect(weights['track:long-1'], greaterThan(0));
    expect(weights['artist:daft punk'], greaterThan(0));
  });

  test('Downloads controller records download, scans storage, prunes, audits and cuts ringtone', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bridge = FakeCoreBridge();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioEngineProvider.overrideWithValue(FakeAudioEngine()),
        coreBridgeProvider.overrideWithValue(bridge),
        vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
        secretStoreProvider.overrideWithValue(FakeSecretStore()),
        storageRootProvider.overrideWithValue(dir.path),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(downloadsControllerProvider.notifier);
    final outcome = await controller.downloadTrack(
      localTrack(),
      format: 'flac',
    );
    expect(outcome?.indexed, isTrue);
    expect(bridge.lastDownloadRequest?.format, 'flac');
    final downloads = await db.downloads();
    expect(downloads.single.status, 'done');
    expect(downloads.single.outputPath, contains('Around The World.flac'));

    await controller.scanStorage(quotaMb: 1024);
    expect(bridge.lastStorageRoot, dir.path);
    expect(bridge.lastQuota, BigInt.from(1024 * 1024 * 1024));
    expect(
      container.read(downloadsControllerProvider).storage?.downloadsBytes,
      BigInt.from(2048),
    );

    await controller.pruneLru(quotaMb: 1024);
    expect(container.read(downloadsControllerProvider).pruned, hasLength(1));

    await controller.compressFlac('in.flac', dir.path);
    expect(
      container.read(downloadsControllerProvider).compressedPath,
      contains('out.opus'),
    );
    await controller.compressFlac('missing.flac', dir.path);
    expect(
      container.read(downloadsControllerProvider).error,
      contains('ffmpeg'),
    );

    await controller.auditLibrary();
    expect(
      container.read(downloadsControllerProvider).audit?.duplicates,
      hasLength(1),
    );
    await controller.ringtoneWaveform('song.flac', points: 32);
    expect(container.read(downloadsControllerProvider).waveform, hasLength(32));
    await controller.ringtoneCut(
      sourcePath: 'song.flac',
      outputPath: 'ring.wav',
      startMs: 0,
      endMs: 1000,
      fadeInMs: 100,
      fadeOutMs: 100,
    );
    expect(
      container.read(downloadsControllerProvider).ringtoneBytes,
      BigInt.from(88200),
    );

    await controller.removeDownload(downloads.single.id);
    expect(await db.downloads(), isEmpty);
  });

  test('Radio tools controller searches, saves custom/favorites, ICY, recording and alarm firing', () async {
    final (db, dir) = await _openDb();
    addTearDown(() async {
      await db.closeDatabase();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bridge = FakeCoreBridge();
    final engine = FakeAudioEngine();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioEngineProvider.overrideWithValue(engine),
        coreBridgeProvider.overrideWithValue(bridge),
        vpnSecretStoreProvider.overrideWithValue(FakeVpnSecretStore()),
        secretStoreProvider.overrideWithValue(FakeSecretStore()),
        storageRootProvider.overrideWithValue(dir.path),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(radioToolsControllerProvider.notifier);
    await controller.refresh();

    await controller.search(query: 'jazz', tag: 'jazz', country: 'US');
    expect(bridge.lastRadioQuery, 'jazz');
    expect(container.read(radioToolsControllerProvider).results, hasLength(1));
    final station = container.read(radioToolsControllerProvider).results.single;
    await controller.saveStation(station);
    await controller.toggleFavorite(station.id);
    expect((await db.favoriteRadioIds()), [station.id]);

    final custom = await controller.addCustom(
      name: 'My Station',
      streamUrl: 'https://radio.example.org/live.mp3',
      tags: 'rock, indie',
    );
    expect(custom?.isCustom, isTrue);
    expect(await db.savedRadioStations(), hasLength(2));
    await Future<void>.delayed(Duration.zero);
    expect(engine.requests.last.uri, 'https://radio.example.org/live.mp3');

    controller.parseIcy(
      'StreamTitle=Daft Punk - Around The World',
      stationName: 'X',
    );
    expect(
      container.read(radioToolsControllerProvider).icy?.parsedArtist,
      'Daft Punk',
    );
    expect(
      controller.parsePlaylist('[playlist]\nFile1=https://x'),
      contains('parsed'),
    );
    await controller.resolvePlaylist('https://x/list.pls');
    expect(
      container.read(radioToolsControllerProvider).info,
      contains('resolved'),
    );

    await controller.startRecording(station: custom!);
    expect(
      container.read(radioToolsControllerProvider).recording?.active,
      isTrue,
    );
    await controller.stopRecording(custom.id);
    expect(bridge.recordingStopped, [custom.id]);
    expect(
      container.read(radioToolsControllerProvider).recording?.active,
      isFalse,
    );

    await controller.saveAlarm(
      label: 'Morning',
      hour: 7,
      minute: 30,
      sourceRef: 'https://radio.example.org/alarm.mp3',
    );
    final alarmNow = DateTime.now();
    await controller.checkAlarms(
      DateTime(alarmNow.year, alarmNow.month, alarmNow.day, 7, 30),
    );
    await Future<void>.delayed(Duration.zero);
    expect(engine.requests.last.uri, 'https://radio.example.org/alarm.mp3');
    final alarm = (await db.alarms()).single;
    final today =
        '${alarmNow.year.toString().padLeft(4, '0')}-${alarmNow.month.toString().padLeft(2, '0')}-${alarmNow.day.toString().padLeft(2, '0')}';
    expect(alarm.lastFiredDate, today);
    await controller.deleteAlarm(alarm.id);
    expect(await db.alarms(), isEmpty);

    await controller.deleteCustom('custom-my-station');
    await controller.deleteCustom(custom.id);
    expect(await db.savedRadioStations(), hasLength(1));
  });
}
