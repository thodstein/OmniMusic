// Drift database for OmniMusic.
//
// The physical schema is defined ONCE in `shared/db_migrations/*.sql` and shared with the native
// Android client. Drift opens the same SQLite file in WAL mode and applies pending migrations inside
// a transaction. Before opening an existing database, the app creates a timestamped backup copy.

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show AssetManifest, rootBundle;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../src/rust/api.dart' as rust;

part 'app_database.g.dart';

/// Latest shared migration version understood by this build.
/// Keep in sync with `shared/db_migrations/NNNN_*.sql` (verified by `cargo xtask db-migration-test`).
const int kLatestSchemaVersion = 3;

/// A migration loaded from bundled assets or from disk in tests.
class SqlMigration {
  const SqlMigration(this.version, this.name, this.sql);
  final int version;
  final String name;
  final String sql;
}

/// Builds an ordered migration list from `(file name, SQL)` pairs such as `0001_initial.sql`.
List<SqlMigration> parseMigrations(Map<String, String> files) {
  final entries = files.entries.where((e) => e.key.endsWith('.sql')).toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  final result = <SqlMigration>[];
  final pattern = RegExp(r'^(\d{4})_([a-z0-9_]+)\.sql$');
  for (final e in entries) {
    final base = e.key.split('/').last;
    final match = pattern.firstMatch(base);
    if (match == null) {
      throw FormatException('Invalid migration file name: ${e.key}');
    }
    result.add(SqlMigration(int.parse(match.group(1)!), base, e.value));
  }
  for (var i = 0; i < result.length; i++) {
    if (result[i].version != i + 1) {
      throw FormatException(
        'Migration version gap: expected ${i + 1}, got ${result[i].version} (${result[i].name})',
      );
    }
  }
  return result;
}

/// Loads every `assets/db_migrations/NNNN_*.sql` bundled with the app and returns them ordered.
Future<List<SqlMigration>> loadBundledMigrations() async {
  final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
  final keys =
      manifest
          .listAssets()
          .where(
            (key) =>
                key.startsWith('assets/db_migrations/') && key.endsWith('.sql'),
          )
          .toList()
        ..sort();
  final files = <String, String>{};
  for (final key in keys) {
    files[key] = await rootBundle.loadString(key);
  }
  return parseMigrations(files);
}

/// Result of applying migrations at open time.
class MigrationReport {
  const MigrationReport({
    required this.fromVersion,
    required this.toVersion,
    required this.applied,
    this.backupPath,
  });

  final int fromVersion;
  final int toVersion;
  final List<String> applied;
  final String? backupPath;
}

@DriftDatabase(tables: [])
class AppDatabase extends _$AppDatabase {
  AppDatabase(
    super.executor, {
    this.schemaVersionOverride = kLatestSchemaVersion,
  });

  final int schemaVersionOverride;

  @override
  int get schemaVersion => schemaVersionOverride;

  /// Shared SQL migrations are executed by [open] inside the raw SQLite `setup` callback, before
  /// Drift's own migration loop runs. Drift only needs to know that schema changes are already
  /// handled; it must never create or alter tables on its own.
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (_) async {},
    onUpgrade: (_, _, _) async {},
    beforeOpen: (_) async {},
  );

  /// Creates a consistent pre-migration backup next to the database. Returns the backup path, or
  /// null when the database does not exist yet.
  static Future<String?> backupBeforeOpen(
    String dbPath, {
    String? backupDir,
    int keep = 5,
  }) async {
    final dbFile = File(dbPath);
    if (!await dbFile.exists() || await dbFile.length() == 0) {
      return null;
    }
    final dir = Directory(backupDir ?? '${dbFile.parent.path}/backups');
    await dir.create(recursive: true);
    final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(':', '-');
    final backup = File('${dir.path}/omnimusic-pre-migration-$stamp.sqlite');
    await dbFile.copy(backup.path);
    final wal = File('$dbPath-wal');
    if (await wal.exists()) {
      await wal.copy('${backup.path}-wal');
    }
    // Prune old backups (best effort).
    final backups =
        (await dir.list().toList())
            .whereType<File>()
            .where(
              (f) =>
                  f.path.contains('omnimusic-pre-migration-') &&
                  f.path.endsWith('.sqlite'),
            )
            .toList()
          ..sort((a, b) => b.path.compareTo(a.path));
    for (final old in backups.skip(keep)) {
      try {
        await old.delete();
        final oldWal = File('${old.path}-wal');
        if (await oldWal.exists()) await oldWal.delete();
      } catch (_) {
        // Backup pruning must never block app startup.
      }
    }
    return backup.path;
  }

  /// Opens the database, backs it up if it already exists, and applies pending shared migrations.
  static Future<(AppDatabase, MigrationReport)> open(
    String dbPath,
    List<SqlMigration> migrations, {
    String? backupDir,
  }) async {
    if (migrations.isEmpty) {
      throw StateError('No shared SQL migrations were loaded');
    }
    final dbFile = File(dbPath);
    await dbFile.parent.create(recursive: true);
    final backupPath = await backupBeforeOpen(dbPath, backupDir: backupDir);

    var fromVersion = 0;
    final applied = <String>[];
    void setup(sqlite.Database raw) {
      raw.execute('PRAGMA journal_mode = WAL;');
      raw.execute('PRAGMA foreign_keys = ON;');
      raw.execute('PRAGMA synchronous = NORMAL;');
      final rows = raw.select('PRAGMA user_version');
      fromVersion = rows.isEmpty ? 0 : (rows.first.values.first as int? ?? 0);
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final migration in migrations) {
        if (migration.version <= fromVersion) continue;
        raw.execute('BEGIN IMMEDIATE');
        try {
          raw.execute(migration.sql);
          raw.execute('PRAGMA user_version = ${migration.version}');
          raw.execute(
            'INSERT OR REPLACE INTO schema_migrations(version, name, applied_at_ms) VALUES (?, ?, ?)',
            [migration.version, migration.name, now],
          );
          raw.execute('COMMIT');
        } catch (_) {
          raw.execute('ROLLBACK');
          rethrow;
        }
        applied.add(migration.name);
      }
    }

    final executor = NativeDatabase(dbFile, setup: setup);
    final database = AppDatabase(
      executor,
      schemaVersionOverride: migrations.last.version,
    );
    // Force open so migrations run before we report the target version.
    await database.customSelect('SELECT 1').get();
    final toVersion = migrations.last.version;
    return (
      database,
      MigrationReport(
        fromVersion: fromVersion,
        toVersion: toVersion,
        applied: applied,
        backupPath: backupPath,
      ),
    );
  }

  /// Stores canonical tracks and their remote provider IDs. Never stores a stream URL.
  Future<void> upsertTracks(List<rust.CanonicalTrack> tracks) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final track in tracks) {
      final cue = track.cue;
      var trackId = track.id;
      final localPath = track.localPath;
      if (localPath != null && localPath.isNotEmpty) {
        final existing = await customSelect(
          'SELECT id FROM tracks WHERE local_path = ? AND title = ? AND COALESCE(cue_track_number, -1) = ? LIMIT 1',
          variables: [
            Variable.withString(localPath),
            Variable.withString(track.title),
            Variable.withInt(cue?.trackNumber ?? -1),
          ],
        ).get();
        if (existing.isNotEmpty) {
          trackId = existing.first.read<String>('id');
        }
      }
      await customStatement(
        '''
INSERT INTO tracks(
  id, title, artists_json, artists_text, album, year, track_number, duration_ms, isrc,
  is_explicit, has_clean_version, cover_url, local_cover_path, local_path, cache_status,
  bitrate_kbps, container, codec, cue_path, cue_track_number, cue_index00_ms, cue_index01_ms,
  cue_end_ms, cue_file_name, added_at_ms, updated_at_ms
) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
ON CONFLICT(id) DO UPDATE SET
  title=excluded.title, artists_json=excluded.artists_json, artists_text=excluded.artists_text,
  album=excluded.album, year=excluded.year, track_number=excluded.track_number,
  duration_ms=excluded.duration_ms, isrc=excluded.isrc, is_explicit=excluded.is_explicit,
  has_clean_version=excluded.has_clean_version, cover_url=excluded.cover_url,
  local_cover_path=excluded.local_cover_path, local_path=excluded.local_path,
  cache_status=excluded.cache_status, bitrate_kbps=excluded.bitrate_kbps,
  container=excluded.container, codec=excluded.codec, cue_path=excluded.cue_path,
  cue_track_number=excluded.cue_track_number, cue_index00_ms=excluded.cue_index00_ms,
  cue_index01_ms=excluded.cue_index01_ms, cue_end_ms=excluded.cue_end_ms,
  cue_file_name=excluded.cue_file_name, updated_at_ms=excluded.updated_at_ms
''',
        [
          trackId,
          track.title,
          _jsonStringList(track.artists),
          track.artists.join(' '),
          track.album,
          track.year,
          track.trackNumber,
          track.durationMs.toInt(),
          track.isrc,
          track.isExplicit ? 1 : 0,
          track.hasCleanVersion ? 1 : 0,
          track.coverUrl,
          track.localCoverPath,
          track.localPath,
          _cacheStatusToDb(track.cacheStatus),
          track.bitrateKbps,
          track.container,
          _codecToDb(track.codec),
          cue?.cuePath,
          cue?.trackNumber,
          cue?.index00Ms.toInt(),
          cue?.index01Ms.toInt(),
          cue?.endMs?.toInt(),
          cue?.fileName,
          track.addedAtMs == 0 ? now : track.addedAtMs,
          now,
        ],
      );
      await customStatement('DELETE FROM track_sources WHERE track_id = ?', [
        trackId,
      ]);
      for (final entry in track.sourceHints.entries) {
        if (entry.value.contains('://')) {
          throw ArgumentError(
            'source hint must be a remote ID, not a URL (${entry.key})',
          );
        }
        await customStatement(
          'INSERT OR REPLACE INTO track_sources(track_id, source_id, remote_id) VALUES (?,?,?)',
          [trackId, entry.key, entry.value],
        );
      }
      final artistText = track.artists.isEmpty ? '' : track.artists.first;
      try {
        await customStatement(
          'INSERT INTO track_search_cache(track_key, title, artist, updated_at_ms) VALUES (?,?,?,?) '
          'ON CONFLICT(track_key) DO UPDATE SET title=excluded.title, artist=excluded.artist, '
          'updated_at_ms=excluded.updated_at_ms',
          [
            '${artistText.toLowerCase()}|${track.title.toLowerCase()}',
            track.title,
            artistText,
            now,
          ],
        );
      } catch (_) {
        // Older schema snapshots (v1 only) do not have track_search_cache yet.
      }
    }
  }

  Future<List<rust.CanonicalTrack>> recentTracks({int limit = 500}) async {
    final rows = await customSelect(
      'SELECT * FROM tracks ORDER BY added_at_ms DESC LIMIT ?',
      variables: [Variable.withInt(limit)],
    ).get();
    final tracks = <rust.CanonicalTrack>[];
    for (final row in rows) {
      tracks.add(await trackFromRow(row));
    }
    return tracks;
  }

  Future<List<rust.CanonicalTrack>> searchTracks(
    String query, {
    int limit = 100,
  }) async {
    final match = _ftsQuery(query);
    if (match.isEmpty) return const [];
    final rows = await customSelect(
      '''
SELECT t.* FROM tracks t
JOIN tracks_fts f ON f.rowid = t.rowid
WHERE tracks_fts MATCH ?
ORDER BY t.added_at_ms DESC LIMIT ?
''',
      variables: [Variable.withString(match), Variable.withInt(limit)],
    ).get();
    final tracks = <rust.CanonicalTrack>[];
    for (final row in rows) {
      tracks.add(await trackFromRow(row));
    }
    return tracks;
  }

  Future<List<String>> trackSourceHints(String trackId) async {
    final rows = await customSelect(
      'SELECT source_id, remote_id FROM track_sources WHERE track_id = ? ORDER BY source_id',
      variables: [Variable.withString(trackId)],
    ).get();
    return rows
        .map(
          (r) =>
              '${r.read<String>('source_id')}:${r.read<String>('remote_id')}',
        )
        .toList();
  }

  Future<int> countTracks() async {
    final row = await customSelect('SELECT COUNT(*) AS c FROM tracks')
        .getSingle();
    return row.read<int>('c');
  }

  Future<void> enqueueOfflineAction(
    String actionType,
    String payloadJson,
  ) async {
    await customStatement(
      'INSERT INTO offline_action_queue(action_type, payload_json, created_at_ms) VALUES (?,?,?)',
      [actionType, payloadJson, DateTime.now().millisecondsSinceEpoch],
    );
  }

  Future<void> closeDatabase() => close();

  Future<rust.CanonicalTrack> trackFromRow(QueryRow row) async {
    final id = row.read<String>('id');
    final hints = await customSelect(
      'SELECT source_id, remote_id FROM track_sources WHERE track_id = ?',
      variables: [Variable.withString(id)],
    ).get();
    final artists = _stringListFromJson(row.read<String>('artists_json'));
    final cuePath = row.readNullable<String>('cue_path');
    rust.CueSlice? cue;
    if (cuePath != null) {
      final cueEnd = row.readNullable<int>('cue_end_ms');
      cue = rust.CueSlice(
        cuePath: cuePath,
        trackNumber: row.read<int>('cue_track_number'),
        index00Ms: BigInt.from(row.read<int>('cue_index00_ms')),
        index01Ms: BigInt.from(row.read<int>('cue_index01_ms')),
        endMs: cueEnd == null ? null : BigInt.from(cueEnd),
        fileName: row.read<String>('cue_file_name'),
      );
    }
    return rust.CanonicalTrack(
      id: id,
      title: row.read<String>('title'),
      artists: artists,
      album: row.readNullable<String>('album'),
      year: row.readNullable<int>('year'),
      trackNumber: row.readNullable<int>('track_number'),
      durationMs: BigInt.from(row.read<int>('duration_ms')),
      isrc: row.readNullable<String>('isrc'),
      isExplicit: row.read<int>('is_explicit') == 1,
      hasCleanVersion: row.read<int>('has_clean_version') == 1,
      coverUrl: row.readNullable<String>('cover_url'),
      localCoverPath: row.readNullable<String>('local_cover_path'),
      localPath: row.readNullable<String>('local_path'),
      cacheStatus: _cacheStatusFromDb(row.read<String>('cache_status')),
      bitrateKbps: row.readNullable<int>('bitrate_kbps'),
      container: row.readNullable<String>('container'),
      codec: _codecFromDb(row.readNullable<String>('codec')),
      addedAtMs: row.read<int>('added_at_ms'),
      sourceHints: {
        for (final h in hints)
          h.read<String>('source_id'): h.read<String>('remote_id'),
      },
      cue: cue,
    );
  }
}

String _jsonStringList(List<String> items) {
  final escaped = items.map(
    (s) => '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"',
  );
  return '[${escaped.join(',')}]';
}

List<String> _stringListFromJson(String raw) {
  final trimmed = raw.trim();
  if (!trimmed.startsWith('[') || !trimmed.endsWith(']')) return const [];
  final inner = trimmed.substring(1, trimmed.length - 1).trim();
  if (inner.isEmpty) return const [];
  final result = <String>[];
  final buffer = StringBuffer();
  var inString = false;
  var escaped = false;
  for (var i = 0; i < inner.length; i++) {
    final ch = inner[i];
    if (escaped) {
      buffer.write(ch);
      escaped = false;
    } else if (ch == r'\') {
      escaped = true;
    } else if (ch == '"') {
      if (inString) {
        result.add(buffer.toString());
        buffer.clear();
        inString = false;
      } else {
        inString = true;
      }
    } else if (inString) {
      buffer.write(ch);
    }
  }
  return result;
}

String _ftsQuery(String raw) {
  final tokens = RegExp(r'[\p{L}\p{N}]+', unicode: true)
      .allMatches(raw)
      .map((m) => m.group(0)!)
      .where((t) => t.isNotEmpty)
      .take(8)
      .map((t) => '"${t.replaceAll('"', '')}"*')
      .toList();
  return tokens.join(' ');
}

String _cacheStatusToDb(rust.CacheStatus status) {
  switch (status) {
    case rust.CacheStatus.none:
      return 'none';
    case rust.CacheStatus.metadata:
      return 'metadata';
    case rust.CacheStatus.cached:
      return 'cached';
    case rust.CacheStatus.downloaded:
      return 'downloaded';
  }
}

rust.CacheStatus _cacheStatusFromDb(String value) {
  switch (value) {
    case 'metadata':
      return rust.CacheStatus.metadata;
    case 'cached':
      return rust.CacheStatus.cached;
    case 'downloaded':
      return rust.CacheStatus.downloaded;
    default:
      return rust.CacheStatus.none;
  }
}

String? _codecToDb(rust.AudioCodec? codec) {
  if (codec == null) return null;
  return codec.name.toUpperCase();
}

rust.AudioCodec? _codecFromDb(String? value) {
  if (value == null) return null;
  for (final codec in rust.AudioCodec.values) {
    if (codec.name.toUpperCase() == value.toUpperCase()) return codec;
  }
  return null;
}
