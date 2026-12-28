import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:omnimusic/core/database/app_database.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;

String _migrationSql() =>
    File('../shared/db_migrations/0001_initial.sql').readAsStringSync();

rust.CueSlice _cue(int track) => rust.CueSlice(
  cuePath: r'C:\Music\Album.cue',
  trackNumber: track,
  index00Ms: BigInt.from(120000),
  index01Ms: BigInt.from(121000),
  endMs: BigInt.from(300000),
  fileName: 'Album.flac',
);

rust.CanonicalTrack _track({
  required String id,
  String title = 'Around The World',
  String localPath = r'C:\Music\Album.flac',
  rust.CueSlice? cue,
}) {
  return rust.CanonicalTrack(
    id: id,
    title: title,
    artists: const ['Daft Punk', 'Todd Edwards'],
    album: 'Homework',
    durationMs: BigInt.from(179000),
    isExplicit: true,
    hasCleanVersion: false,
    localPath: localPath,
    cacheStatus: rust.CacheStatus.downloaded,
    bitrateKbps: 900,
    container: 'flac',
    codec: rust.AudioCodec.flac,
    addedAtMs: 1700000000000,
    sourceHints: const {'local': 'Album.flac'},
    cue: cue,
  );
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('omnimusic-db-test-');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('parseMigrations sorts, validates names and rejects gaps', () {
    final migrations = parseMigrations({
      'assets/db_migrations/0002_second.sql': 'SELECT 2;',
      'assets/db_migrations/0001_initial.sql': 'SELECT 1;',
      'assets/radio.json': '{}',
    });
    expect(migrations.map((m) => m.name), [
      '0001_initial.sql',
      '0002_second.sql',
    ]);
    expect(
      () => parseMigrations({'0002_gap.sql': 'SELECT 1;'}),
      throwsFormatException,
    );
    expect(
      () => parseMigrations({'init.sql': 'SELECT 1;'}),
      throwsFormatException,
    );
  });

  test(
    'opens fresh DB in WAL, applies migration, backs up and reopens',
    () async {
      final dbPath = p.join(tempDir.path, 'omnimusic.sqlite');
      final backupDir = p.join(tempDir.path, 'backups');
      final migrations = parseMigrations({'0001_initial.sql': _migrationSql()});

      final (db, report) = await AppDatabase.open(
        dbPath,
        migrations,
        backupDir: backupDir,
      );
      expect(report.fromVersion, 0);
      expect(report.toVersion, 1);
      expect(report.applied, ['0001_initial.sql']);
      expect(report.backupPath, isNull);

      final journal = await db.customSelect('PRAGMA journal_mode').getSingle();
      expect(journal.data.values.first.toString().toLowerCase(), 'wal');
      final version = await db.customSelect('PRAGMA user_version').getSingle();
      expect(version.data.values.first, 1);

      await db.upsertTracks([_track(id: 'fresh-id', cue: _cue(1))]);
      expect(await db.countTracks(), 1);
      await db.closeDatabase();

      final (reopened, secondReport) = await AppDatabase.open(
        dbPath,
        migrations,
        backupDir: backupDir,
      );
      expect(secondReport.fromVersion, 1);
      expect(secondReport.applied, isEmpty);
      expect(secondReport.backupPath, isNotNull);
      expect(File(secondReport.backupPath!).existsSync(), isTrue);
      await reopened.closeDatabase();
    },
  );

  test('upsert deduplicates rescan by local path/title/cue number and enforces no URL hints', () async {
    final dbPath = p.join(tempDir.path, 'omnimusic.sqlite');
    final (db, _) = await AppDatabase.open(
      dbPath,
      parseMigrations({'0001_initial.sql': _migrationSql()}),
      backupDir: p.join(tempDir.path, 'backups'),
    );

    await db.upsertTracks([
      _track(id: 'scan-1-a', title: 'One More Time', cue: _cue(1)),
      _track(id: 'scan-1-b', title: 'Aerodynamic', cue: _cue(2)),
    ]);
    await db.upsertTracks([
      _track(id: 'scan-2-a', title: 'One More Time', cue: _cue(1)),
    ]);
    expect(await db.countTracks(), 2);

    final tracks = await db.recentTracks();
    final oneMore = tracks.firstWhere((t) => t.title == 'One More Time');
    expect(oneMore.artists, ['Daft Punk', 'Todd Edwards']);
    expect(oneMore.durationMs, BigInt.from(179000));
    expect(oneMore.cue?.trackNumber, 1);
    expect(oneMore.cue?.index01Ms, BigInt.from(121000));
    expect(oneMore.sourceHints, {'local': 'Album.flac'});

    final fts = await db.searchTracks('Aerodynamic');
    expect(fts.map((t) => t.title), ['Aerodynamic']);

    final bad = _track(
      id: 'bad',
      title: 'Bad hint',
    ).copyWithSourceHints({'youtube': 'https://example.org/stream'});
    await expectLater(db.upsertTracks([bad]), throwsArgumentError);
    await db.closeDatabase();
  });
}

extension on rust.CanonicalTrack {
  rust.CanonicalTrack copyWithSourceHints(Map<String, String> hints) {
    return rust.CanonicalTrack(
      id: id,
      title: title,
      artists: artists,
      album: album,
      year: year,
      trackNumber: trackNumber,
      durationMs: durationMs,
      isrc: isrc,
      isExplicit: isExplicit,
      hasCleanVersion: hasCleanVersion,
      coverUrl: coverUrl,
      localCoverPath: localCoverPath,
      localPath: localPath,
      cacheStatus: cacheStatus,
      bitrateKbps: bitrateKbps,
      container: container,
      codec: codec,
      addedAtMs: addedAtMs,
      sourceHints: hints,
      cue: cue,
    );
  }
}
