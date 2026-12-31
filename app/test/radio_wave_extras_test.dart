import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/home_wave/home_wave_page.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/player/player_page.dart';
import 'package:omnimusic/features/radio/radio_playlist_import.dart';
import 'package:omnimusic/features/radio/radio_tools_controller.dart';
import 'package:omnimusic/features/radio/radio_tools_page.dart';
import 'package:omnimusic/features/wave/wave_controller.dart';
import 'package:omnimusic/features/wave/wave_page.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;

import 'support/fakes.dart';
import 'support/harness.dart';

String _migration(String name) =>
    File('../shared/db_migrations/$name').readAsStringSync();

/// In-memory database with migrations 0001..0003 applied via raw SQLite setup.
Future<AppDatabase> _openMemoryDb() async {
  final migrations = parseMigrations({
    '0001_initial.sql': _migration('0001_initial.sql'),
    '0002_sprints_2_7.sql': _migration('0002_sprints_2_7.sql'),
    '0003_sprint_extensions.sql': _migration('0003_sprint_extensions.sql'),
  });
  final executor = NativeDatabase.memory(
    setup: (raw) {
      for (final migration in migrations) {
        raw.execute(migration.sql);
      }
    },
  );
  final db = AppDatabase(
    executor,
    schemaVersionOverride: migrations.last.version,
  );
  await db.customSelect('SELECT 1').get();
  return db;
}

rust.CanonicalTrack _track({
  required String id,
  required String title,
  int addedAtMs = 1000,
  String? localPath,
  Map<String, String> sourceHints = const {'deezer': '1'},
}) {
  return rust.CanonicalTrack(
    id: id,
    title: title,
    artists: const ['Daft Punk'],
    album: 'Homework',
    durationMs: BigInt.from(180000),
    isExplicit: false,
    hasCleanVersion: false,
    localPath: localPath,
    cacheStatus: rust.CacheStatus.metadata,
    addedAtMs: addedAtMs,
    sourceHints: sourceHints,
  );
}

Future<void> _insertPlay(
  AppDatabase db,
  String? trackId,
  int startedAtMs, {
  int msPlayed = 180000,
}) {
  return db.customStatement(
    'INSERT INTO play_history(track_id, started_at_ms, ms_played, completed, skipped_early, context) '
    'VALUES (?,?,?,1,0,?)',
    [trackId, startedAtMs, msPlayed, 'library'],
  );
}

Future<void> _flush(WidgetTester tester) async {
  await tester.runAsync(
    () async => Future<void>.delayed(const Duration(milliseconds: 80)),
  );
  await tester.pumpAndSettle();
}

Finder _pageScrollable(String storageKey) => find
    .descendant(
      of: find.byKey(PageStorageKey<String>(storageKey)),
      matching: find.byType(Scrollable),
    )
    .first;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('radio playlist parser', () {
    test(
      'parses extended M3U with EXTINF, playlist name, duplicates and junk',
      () {
        const text = '''
#EXTM3U
#PLAYLIST:Моё радио
#EXTINF:-1 tvg-id="rock" group-title="Rock",Rock FM
  https://rock.example.org/stream  
#EXTINF:-1,Джаз
http://jazz.example.org/live.mp3
#EXTINF:-1,Duplicate name
https://rock.example.org/stream
ftp://bad.example.org/stream
this is not a url
''';
        final result = parseRadioPlaylistText(text);
        expect(result.playlistName, 'Моё радио');
        expect(result.entries, hasLength(2));
        expect(result.entries[0].name, 'Rock FM');
        expect(result.entries[0].url, 'https://rock.example.org/stream');
        expect(result.entries[1].name, 'Джаз');
        expect(result.entries[1].url, 'http://jazz.example.org/live.mp3');
        expect(result.rejected, 2);
      },
    );

    test('rejects dangling EXTINF and invalid schemes, dedupes URLs', () {
      const text = '''
#EXTINF:-1,First without url
#EXTINF:-1,Second
https://a.example.org/s1
https://a.example.org/s1
javascript:alert(1)
https://
''';
      final result = parseRadioPlaylistText(text);
      expect(result.entries, hasLength(1));
      expect(result.entries.single.name, 'Second');
      expect(result.entries.single.url, 'https://a.example.org/s1');
      expect(result.rejected, 3);
    });

    test('parses plain URL-per-line lists with fallback names', () {
      const text = '''
  https://a.example.org/stream/alpha.mp3
  https://b.example.org/beta
https://a.example.org/stream/alpha.mp3
file:///tmp/local.m3u
''';
      final result = parseRadioPlaylistText(text);
      expect(result.entries.map((e) => e.name).toList(), ['alpha', 'beta']);
      expect(
        result.entries.first.url,
        'https://a.example.org/stream/alpha.mp3',
      );
      expect(result.rejected, 1);
    });

    test(
      'parses PLS with File/Title/Length in any order and rejects local files',
      () {
        const text = '''
[playlist]
NumberOfEntries=3
File1=https://one.example.org/stream.mp3
Title1=One FM
Length1=-1
Title2=Two FM
File2=http://two.example.org:8000/live
Title2=Two FM
Length2=-1
File3=file:///C:/local.pls
Title3=Local
''';
        final result = parseRadioPlaylistText(text);
        expect(result.entries, hasLength(2));
        expect(result.entries[0].name, 'One FM');
        expect(result.entries[0].url, 'https://one.example.org/stream.mp3');
        expect(result.entries[1].name, 'Two FM');
        expect(result.entries[1].url, 'http://two.example.org:8000/live');
        expect(result.rejected, 1);
      },
    );

    test('uses fallback name when PLS title is empty', () {
      const text = '''
[playlist]
File1=https://one.example.org/live.stream
Title1=
File2=https://two.example.org
''';
      final result = parseRadioPlaylistText(text);
      expect(result.entries.map((e) => e.name).toList(), [
        'live',
        'two.example.org',
      ]);
    });
  });

  group('chapter position fraction', () {
    test('clamps chapter starts to the 0..1 progress range', () {
      expect(chapterPositionFraction(0, 180000), 0.0);
      expect(chapterPositionFraction(45000, 180000), closeTo(0.25, 1e-9));
      expect(chapterPositionFraction(200000, 180000), 1.0);
      expect(chapterPositionFraction(1000, 0), 0.0);
      expect(chapterPositionFraction(-500, 180000), 0.0);
    });
  });

  group('radio/wave repository additions', () {
    late AppDatabase db;

    setUp(() async {
      db = await _openMemoryDb();
    });

    tearDown(() async {
      await db.closeDatabase();
    });

    test('onThisDayTracks returns distinct tracks from previous years newest first', () async {
      final now = DateTime.now();
      final lastYear = DateTime(now.year - 1, now.month, now.day, 12);
      final twoYearsAgo = DateTime(now.year - 2, now.month, now.day, 9);
      final currentYearSameDay = DateTime(now.year, now.month, now.day, 12);
      final otherDay = DateTime(
        now.year - 1,
        now.month,
        now.day == 1 ? 2 : now.day - 1,
        12,
      );
      await db.upsertTracks([
        _track(id: 'a', title: 'Last Year Song'),
        _track(id: 'b', title: 'Two Years Song'),
        _track(id: 'c', title: 'Current Year Song'),
        _track(id: 'd', title: 'Other Day Song'),
      ]);
      await _insertPlay(db, 'a', lastYear.millisecondsSinceEpoch);
      await _insertPlay(db, 'a', twoYearsAgo.millisecondsSinceEpoch);
      await _insertPlay(db, 'b', twoYearsAgo.millisecondsSinceEpoch);
      await _insertPlay(db, 'c', currentYearSameDay.millisecondsSinceEpoch);
      await _insertPlay(db, 'd', otherDay.millisecondsSinceEpoch);

      final tracks = await db.onThisDayTracks(
        month: now.month,
        day: now.day,
        currentYear: now.year,
      );
      expect(tracks.map((t) => t.id).toList(), ['a', 'b']);
      expect(tracks.first.title, 'Last Year Song');
    });

    test('topTracksSince aggregates play counts inside the window', () async {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final since = nowMs - const Duration(days: 7).inMilliseconds;
      await db.upsertTracks([
        _track(id: 'a', title: 'Replay Song'),
        _track(id: 'b', title: 'Once Song'),
      ]);
      await _insertPlay(db, 'a', nowMs - 1000, msPlayed: 100000);
      await _insertPlay(db, 'a', nowMs - 2000, msPlayed: 100000);
      await _insertPlay(db, 'a', since - 1, msPlayed: 100000); // too old
      await _insertPlay(db, 'a', nowMs - 3000, msPlayed: 50000);
      await _insertPlay(db, 'b', nowMs - 4000, msPlayed: 60000);

      final top = await db.topTracksSince(since);
      expect(top, hasLength(2));
      expect(top.first.trackId, 'a');
      expect(top.first.title, 'Replay Song');
      expect(top.first.artist, 'Daft Punk');
      expect(top.first.playCount, 3);
      expect(top.first.totalMs, 250000);
      expect(top[1].trackId, 'b');
      expect(top[1].playCount, 1);
    });

    test(
      'forgottenTracks skips recently played tracks and orders by added_at',
      () async {
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final cutoff = nowMs - const Duration(days: 90).inMilliseconds;
        await db.upsertTracks([
          _track(id: 'recent', title: 'Recent Play', addedAtMs: 1000),
          _track(id: 'never', title: 'Never Played', addedAtMs: 2000),
          _track(id: 'old', title: 'Old Play', addedAtMs: 3000),
        ]);
        await _insertPlay(db, 'recent', nowMs - 1000);
        await _insertPlay(db, 'old', cutoff - 5000);

        final forgotten = await db.forgottenTracks(playedSinceMs: cutoff);
        expect(forgotten.map((t) => t.id).toList(), ['never', 'old']);
      },
    );

    test(
      'radio history entries, station lookup and typed ban entries',
      () async {
        const station = rust.RadioStation(
          id: 'rb-1',
          name: 'Radio One',
          streamUrl: 'https://one.example.org/stream',
          countryCode: 'RU',
          tags: ['pop'],
          codec: 'MP3',
          bitrateKbps: 128,
          regionRoute: rust.RegionRoute.directRf,
          isCustom: false,
        );
        await db.upsertRadioStation(station);
        final resolved = await db.radioStationById('rb-1');
        expect(resolved?.name, 'Radio One');
        expect(await db.radioStationById('missing'), isNull);

        final historyId = await db.startRadioHistory('rb-1');
        await db.finishRadioHistory(historyId);
        final history = await db.radioHistoryEntries();
        expect(history, hasLength(1));
        expect(history.single.stationId, 'rb-1');
        expect(history.single.endedAtMs, isNotNull);

        await db.addBan('artist', 'Daft Punk', reason: 'skip');
        await db.addBan('track', 'Some Song');
        final entries = await db.banEntries();
        expect(entries, hasLength(2));
        final artist = entries.firstWhere((e) => e.type == 'artist');
        expect(artist.key, 'Daft Punk');
        expect(artist.reason, 'skip');
        expect(artist.summary, 'artist:Daft Punk — skip');
      },
    );
  });

  test('wave controller re-filters the plan when bans change', () async {
    final db = await _openMemoryDb();
    addTearDown(db.closeDatabase);
    await db.upsertTracks([
      _track(id: 't1', title: 'One'),
      _track(id: 't2', title: 'Two'),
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
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(waveControllerProvider.notifier);
    await controller.refresh();
    await controller.generate();
    expect(container.read(waveControllerProvider).plan?.tracks, hasLength(2));

    await controller.ban('artist', 'Daft Punk', reason: 'test');
    expect(container.read(waveControllerProvider).banEntries, hasLength(1));
    expect(container.read(waveControllerProvider).plan?.tracks, isEmpty);

    await controller.removeBan('artist', 'Daft Punk');
    expect(container.read(waveControllerProvider).banEntries, isEmpty);
    expect(container.read(waveControllerProvider).plan?.tracks, hasLength(2));
  });

  testWidgets('wave page ban list adds and removes artist/track bans', (
    tester,
  ) async {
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
      find.text('Запрещённые исполнители и треки'),
      250,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Запрещённые исполнители и треки'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(
      find.byKey(const ValueKey('wave-ban-artist-field')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('wave-ban-artist-field')),
      'Daft Punk',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('wave-ban-artist-add')),
    );
    await tester.tap(find.byKey(const ValueKey('wave-ban-artist-add')));
    await _flush(tester);
    await tester.ensureVisible(
      find.byKey(const ValueKey('wave-ban-track-field')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('wave-ban-track-field')),
      'Some Song',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('wave-ban-track-add')),
    );
    await tester.tap(find.byKey(const ValueKey('wave-ban-track-add')));
    await _flush(tester);

    final bans = (await tester.runAsync(h.db.bannedWaveKeys))!;
    expect(bans, containsAll(['artist:Daft Punk', 'track:Some Song']));
    expect(find.byKey(const ValueKey('wave-ban-remove-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('wave-ban-remove-1')), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('wave-ban-remove-0')));
    await tester.tap(find.byKey(const ValueKey('wave-ban-remove-0')));
    await _flush(tester);
    expect((await tester.runAsync(h.db.bannedWaveKeys))!, hasLength(1));
    await tester.ensureVisible(find.byKey(const ValueKey('wave-ban-remove-0')));
    await tester.tap(find.byKey(const ValueKey('wave-ban-remove-0')));
    await _flush(tester);
    expect((await tester.runAsync(h.db.bannedWaveKeys))!, isEmpty);
    expect(find.text('Запретов пока нет.'), findsOneWidget);
  });

  testWidgets('player shows chapter markers and active chapter label', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    await tester.runAsync(() async {
      await h.db.saveChapter(trackId: 'track-1', title: 'Intro', startMs: 0);
      await h.db.saveChapter(
        trackId: 'track-1',
        title: 'Chorus',
        startMs: 90000,
      );
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: const MaterialApp(home: PlayerPage()),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(PlayerPage)),
    );
    await tester.runAsync(() async {
      await container
          .read(playerControllerProvider.notifier)
          .playItem(PlayerQueueItem.fromLocalTrack(localTrack(id: 'track-1')));
    });
    await _flush(tester);

    expect(
      find.byKey(const ValueKey('player-chapter-marker-0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('player-chapter-marker-1')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('player-chapter-label')))
          .data,
      contains('Intro'),
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey('player-chapter-marker-1')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('player-chapter-marker-1')));
    await _flush(tester);
    expect(h.engine.snapshot.position, const Duration(milliseconds: 90000));
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('player-chapter-label')))
          .data,
      contains('Chorus'),
    );
  });

  testWidgets('home shows On This Day, Replay and Forgotten shelves from DB', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;
    final lastYear = DateTime(now.year - 1, now.month, now.day, 12);
    await tester.runAsync(() async {
      await h.db.upsertTracks([
        _track(id: 'on-day', title: 'Old Day Song', addedAtMs: 100),
        _track(id: 'replay', title: 'Replay Song', addedAtMs: 200),
        _track(id: 'forgot', title: 'Forgotten Song', addedAtMs: 300),
      ]);
      await _insertPlay(h.db, 'on-day', lastYear.millisecondsSinceEpoch);
      await _insertPlay(h.db, 'replay', nowMs - 1000);
      await _insertPlay(h.db, 'replay', nowMs - 2000);
      await _insertPlay(
        h.db,
        'forgot',
        nowMs - const Duration(days: 200).inMilliseconds,
      );
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: const MaterialApp(home: Scaffold(body: HomeWavePage())),
      ),
    );
    await tester.pumpAndSettle();

    final homeScroll = _pageScrollable('home-scroll');
    await tester.scrollUntilVisible(
      find.text('В этот день'),
      200,
      scrollable: homeScroll,
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('home-on-this-day-on-day')),
      findsOneWidget,
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('home-on-this-day-on-day')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('home-on-this-day-on-day')));
    await _flush(tester);
    expect(h.engine.requests, isNotEmpty);

    await tester.scrollUntilVisible(
      find.text('На репите'),
      200,
      scrollable: homeScroll,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home-replay-replay')), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('Забытые'),
      200,
      scrollable: homeScroll,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const ValueKey('home-forgotten-forgot')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home-forgotten-forgot')), findsOneWidget);
  });

  testWidgets('radio tools saved stations filter chips and history list', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    await tester.runAsync(() async {
      await h.db.upsertRadioStation(
        const rust.RadioStation(
          id: 'rb-1',
          name: 'Radio One',
          streamUrl: 'https://one.example.org/stream',
          countryCode: 'RU',
          tags: [],
          codec: 'MP3',
          bitrateKbps: 128,
          regionRoute: rust.RegionRoute.directRf,
          isCustom: false,
        ),
      );
      await h.db.upsertRadioStation(
        const rust.RadioStation(
          id: 'custom-two',
          name: 'Custom Two',
          streamUrl: 'https://two.example.org/stream',
          countryCode: 'XX',
          tags: [],
          codec: 'MP3',
          bitrateKbps: 128,
          regionRoute: rust.RegionRoute.proxyEu,
          isCustom: true,
        ),
      );
      await h.db.toggleRadioFavorite('rb-1');
      final historyId = await h.db.startRadioHistory('rb-1');
      await h.db.finishRadioHistory(historyId);
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: const MaterialApp(home: RadioToolsPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('radio-filter-favorites')),
      250,
      scrollable: _pageScrollable('radio-tools-scroll'),
    );
    await tester.pumpAndSettle();

    expect(find.text('Radio One'), findsOneWidget);
    expect(find.text('Custom Two'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('radio-filter-favorites')),
    );
    await tester.tap(find.byKey(const ValueKey('radio-filter-favorites')));
    await tester.pumpAndSettle();
    expect(find.text('Radio One'), findsOneWidget);
    expect(find.text('Custom Two'), findsNothing);

    await tester.ensureVisible(
      find.byKey(const ValueKey('radio-filter-history')),
    );
    await tester.tap(find.byKey(const ValueKey('radio-filter-history')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('radio-history-1')), findsOneWidget);
    expect(find.text('Radio One'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('radio-history-1')));
    await tester.tap(find.byKey(const ValueKey('radio-history-1')));
    await _flush(tester);
    expect(
      h.engine.requests.last.uri.toString(),
      'https://one.example.org/stream',
    );
  });

  testWidgets('radio tools import dialog parses M3U and skips duplicates', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    await tester.runAsync(() async {
      await h.db.upsertRadioStation(
        const rust.RadioStation(
          id: 'custom-existing',
          name: 'Existing',
          streamUrl: 'https://import.example.org/stream',
          countryCode: 'XX',
          tags: [],
          codec: 'MP3',
          bitrateKbps: 128,
          regionRoute: rust.RegionRoute.proxyEu,
          isCustom: true,
        ),
      );
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: const MaterialApp(home: RadioToolsPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('radio-import-m3u-open')),
      250,
      scrollable: _pageScrollable('radio-tools-scroll'),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const ValueKey('radio-import-m3u-open')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('radio-import-m3u-open')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('radio-import-m3u-dialog')),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const ValueKey('radio-import-m3u-text')),
      '#EXTM3U\n'
      '#EXTINF:-1,Existing Dup\nhttps://import.example.org/stream\n'
      '#EXTINF:-1,Fresh FM\nhttps://fresh.example.org/live\n'
      'ftp://ignored.example.org/stream\n',
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('radio-import-m3u-preview')))
          .data,
      contains('Станций: 2'),
    );

    await tester.tap(find.byKey(const ValueKey('radio-import-m3u-confirm')));
    await _flush(tester);
    final saved = (await tester.runAsync(h.db.savedRadioStations))!;
    expect(
      saved.map((s) => s.name).toList(),
      containsAll(['Existing', 'Fresh FM']),
    );
    expect(saved, hasLength(2));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(RadioToolsPage)),
    );
    expect(
      container.read(radioToolsControllerProvider).info,
      contains('добавлено 1, пропущено 1'),
    );
  });

  test('alarm fade-in ramps volume and cancels on delete', () async {
    final h = await createHarness();
    addTearDown(h.dispose);
    final container = ProviderContainer(overrides: h.overrides());
    addTearDown(container.dispose);
    final controller = container.read(radioToolsControllerProvider.notifier);
    await controller.refresh();

    await controller.saveAlarm(
      label: 'Fade',
      hour: 7,
      minute: 30,
      sourceRef: 'https://radio.example.org/alarm.mp3',
      fadeSeconds: 1,
    );
    final alarm = (await h.db.alarms()).single;
    expect(alarm.fadeSeconds, 1);
    expect(h.engine.volume, 1.0);

    expect(await controller.fireAlarm(id: alarm.id), isTrue);
    expect(h.engine.volume, 0.0);
    await Future<void>.delayed(const Duration(milliseconds: 1400));
    expect(h.engine.volume, closeTo(1.0, 0.001));

    await controller.deleteAlarm(alarm.id);
  });

  test(
    'alarm with zero fadeSeconds sets volume immediately and delete restores',
    () async {
      final h = await createHarness();
      addTearDown(h.dispose);
      final container = ProviderContainer(overrides: h.overrides());
      addTearDown(container.dispose);
      final controller = container.read(radioToolsControllerProvider.notifier);
      await controller.refresh();

      await controller.saveAlarm(
        label: 'Instant',
        hour: 8,
        minute: 0,
        sourceRef: 'https://radio.example.org/instant.mp3',
        fadeSeconds: 0,
      );
      final instantAlarm = (await h.db.alarms()).single;
      expect(await controller.fireAlarm(id: instantAlarm.id), isTrue);
      expect(h.engine.volume, 1.0);
      await controller.deleteAlarm(instantAlarm.id);

      await controller.saveAlarm(
        label: 'Long fade',
        hour: 9,
        minute: 0,
        sourceRef: 'https://radio.example.org/long.mp3',
        fadeSeconds: 30,
      );
      final longAlarm = (await h.db.alarms()).single;
      expect(await controller.fireAlarm(id: longAlarm.id), isTrue);
      expect(h.engine.volume, 0.0);
      await controller.deleteAlarm(longAlarm.id);
      expect(h.engine.volume, 1.0);
    },
  );
}
