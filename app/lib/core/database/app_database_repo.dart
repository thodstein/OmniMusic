// Repository helpers for the shared SQLite schema (migrations 0001 + 0002 + 0003).
// All SQL is parameterized; stream URLs are never stored for tracks (radio stations excepted).
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../src/rust/api.dart' as rust;
import 'app_database.dart';

const _uuid = Uuid();
int _now() => DateTime.now().millisecondsSinceEpoch;

class DbPlaylist {
  const DbPlaylist({
    required this.id,
    required this.name,
    this.description,
    required this.isSmart,
    this.smartRulesJson,
  });
  final String id;
  final String name;
  final String? description;
  final bool isSmart;
  final String? smartRulesJson;
}

class DbDownload {
  const DbDownload({
    required this.id,
    required this.trackId,
    required this.title,
    required this.artistsJson,
    required this.sourceId,
    required this.quality,
    required this.format,
    required this.status,
    required this.progressBytes,
    required this.totalBytes,
    required this.outputPath,
    required this.error,
    required this.createdAtMs,
    required this.updatedAtMs,
  });
  final String id;
  final String? trackId;
  final String title;
  final String artistsJson;
  final String? sourceId;
  final String quality;
  final String format;
  final String status;
  final int progressBytes;
  final int totalBytes;
  final String? outputPath;
  final String? error;
  final int createdAtMs;
  final int updatedAtMs;

  List<String> get artists =>
      (jsonDecode(artistsJson) as List).cast<String>().toList();
}

DbDownload _dbDownloadFromRow(QueryRow row) => DbDownload(
  id: row.read<String>('id'),
  trackId: row.readNullable<String>('track_id'),
  title: row.read<String>('title'),
  artistsJson: row.read<String>('artists_json'),
  sourceId: row.readNullable<String>('source_id'),
  quality: row.read<String>('quality'),
  format: row.read<String>('format'),
  status: row.read<String>('status'),
  progressBytes: row.read<int>('progress_bytes'),
  totalBytes: row.read<int>('total_bytes'),
  outputPath: row.readNullable<String>('output_path'),
  error: row.readNullable<String>('error'),
  createdAtMs: row.read<int>('created_at_ms'),
  updatedAtMs: row.read<int>('updated_at_ms'),
);

class DbPosition {
  const DbPosition(this.positionMs, this.durationMs);
  final int positionMs;
  final int durationMs;
}

/// Aggregated play stats for one track inside a time window («На репите»).
class DbTopTrack {
  const DbTopTrack({
    required this.trackId,
    required this.title,
    required this.artist,
    required this.playCount,
    required this.totalMs,
  });
  final String trackId;
  final String title;
  final String artist;
  final int playCount;
  final int totalMs;
}

/// Typed radio listening history row from `radio_history`.
class DbRadioHistoryEntry {
  const DbRadioHistoryEntry({
    required this.id,
    required this.stationId,
    required this.startedAtMs,
    required this.endedAtMs,
    required this.recordingPath,
  });
  final int id;
  final String stationId;
  final int startedAtMs;
  final int? endedAtMs;
  final String? recordingPath;
}

/// Typed ban list row used by the Global Ban List UI.
class DbBanEntry {
  const DbBanEntry({
    required this.type,
    required this.key,
    required this.reason,
  });
  final String type;
  final String key;
  final String? reason;

  String get composite => '$type:$key';
  String get summary => reason == null ? composite : '$composite — $reason';
}

/// Default lifetime of a `track_search_cache` entry before it must be refreshed/invalidated.
const int kTrackSearchCacheTtlMs = 7 * 24 * 60 * 60 * 1000;

class DbTrackSearchCacheEntry {
  const DbTrackSearchCacheEntry({
    required this.trackKey,
    required this.title,
    required this.artist,
    required this.updatedAtMs,
  });

  final String trackKey;
  final String title;
  final String artist;
  final int updatedAtMs;
}

String _escapeLike(String value) =>
    value.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

class DbAlarm {
  const DbAlarm({
    required this.id,
    required this.label,
    required this.hour,
    required this.minute,
    required this.daysMask,
    required this.sourceType,
    required this.sourceRef,
    required this.fadeSeconds,
    required this.enabled,
    required this.lastFiredDate,
  });
  final String id;
  final String label;
  final int hour;
  final int minute;
  final int daysMask;
  final String sourceType;
  final String? sourceRef;
  final int fadeSeconds;
  final bool enabled;
  final String? lastFiredDate;

  String get timeLabel =>
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
}

class DbDspProfile {
  const DbDspProfile({
    required this.deviceId,
    required this.presetId,
    required this.autoEqModel,
    required this.replayGainTargetLufs,
    required this.drcEnabled,
    required this.crossfadeMs,
    required this.bitPerfect,
  });
  final String deviceId;
  final String? presetId;
  final String? autoEqModel;
  final double replayGainTargetLufs;
  final bool drcEnabled;
  final int crossfadeMs;
  final bool bitPerfect;
}

class DbClip {
  const DbClip({
    required this.id,
    required this.trackId,
    required this.title,
    required this.sourcePath,
    required this.videoUrl,
    required this.startMs,
    required this.endMs,
    required this.coverUrl,
    required this.createdAtMs,
  });
  final String id;
  final String? trackId;
  final String title;
  final String? sourcePath;
  final String? videoUrl;
  final int startMs;
  final int? endMs;
  final String? coverUrl;
  final int createdAtMs;
}

class DbChapter {
  const DbChapter({
    required this.id,
    required this.trackId,
    required this.title,
    required this.startMs,
    required this.endMs,
  });
  final int id;
  final String trackId;
  final String title;
  final int startMs;
  final int? endMs;
}

class DbEqPreset {
  const DbEqPreset({
    required this.id,
    required this.name,
    required this.bandsJson,
    required this.outputDeviceId,
  });
  final String id;
  final String name;
  final String bandsJson;
  final String? outputDeviceId;
}

class DbNowPlaying {
  const DbNowPlaying({
    required this.title,
    required this.artist,
    required this.source,
    required this.recognizedAtMs,
    required this.metadataJson,
  });
  final String title;
  final String? artist;
  final String source;
  final int recognizedAtMs;
  final String metadataJson;
}

class DbChord {
  const DbChord({
    required this.title,
    required this.artist,
    required this.originalKey,
    required this.content,
    required this.format,
    required this.source,
  });
  final String title;
  final String artist;
  final String? originalKey;
  final String content;
  final String format;
  final String source;
}

extension AppDatabaseRepo on AppDatabase {
  Future<List<QueryRow>> selectRows(
    String sql, [
    List<Variable<Object>> variables = const [],
  ]) => customSelect(sql, variables: variables).get();

  // ---- settings ---------------------------------------------------------------------------
  Future<String?> getSetting(String key) async {
    final rows = await selectRows(
      'SELECT value_json FROM settings WHERE key = ?',
      [Variable<String>(key)],
    );
    return rows.isEmpty ? null : rows.first.read<String>('value_json');
  }

  Future<void> setSetting(String key, String valueJson) => customStatement(
    'INSERT INTO settings(key, value_json, updated_at_ms) VALUES (?,?,?) '
    'ON CONFLICT(key) DO UPDATE SET value_json=excluded.value_json, updated_at_ms=excluded.updated_at_ms',
    [key, valueJson, _now()],
  );

  // ---- playlists / favorites --------------------------------------------------------------
  Future<String> createPlaylist({
    required String name,
    String? description,
    bool isSmart = false,
    String? smartRulesJson,
  }) async {
    final id = _uuid.v4();
    final now = _now();
    await customStatement(
      'INSERT INTO playlists(id, name, description, is_smart, smart_rules_json, created_at_ms, updated_at_ms) '
      'VALUES (?,?,?,?,?,?,?)',
      [id, name, description, isSmart ? 1 : 0, smartRulesJson, now, now],
    );
    return id;
  }

  Future<List<DbPlaylist>> playlists() async {
    final rows = await selectRows(
      'SELECT id, name, description, is_smart, smart_rules_json FROM playlists '
      'ORDER BY updated_at_ms DESC',
    );
    return rows
        .map(
          (r) => DbPlaylist(
            id: r.read<String>('id'),
            name: r.read<String>('name'),
            description: r.readNullable<String>('description'),
            isSmart: r.read<int>('is_smart') == 1,
            smartRulesJson: r.readNullable<String>('smart_rules_json'),
          ),
        )
        .toList();
  }

  Future<void> deletePlaylist(String id) async {
    await customStatement('DELETE FROM playlists WHERE id = ?', [id]);
  }

  /// Smart playlists ordered by last update (newest first).
  Future<List<DbPlaylist>> smartPlaylists() async {
    final all = await playlists();
    return all.where((playlist) => playlist.isSmart).toList();
  }

  /// Persists the serialized ruleset of a playlist and bumps its `updated_at_ms`.
  Future<bool> updatePlaylistSmartRules(String id, String? rulesJson) async {
    final changed = await customUpdate(
      'UPDATE playlists SET smart_rules_json = ?, updated_at_ms = ? WHERE id = ?',
      variables: [
        Variable<String>(rulesJson),
        Variable<int>(_now()),
        Variable<String>(id),
      ],
    );
    return changed > 0;
  }

  /// Every library track together with the per-track BPM/Camelot/energy features map.
  Future<
    ({
      List<rust.CanonicalTrack> tracks,
      Map<String, rust.TrackFeatures> features,
    })
  >
  allTracksWithFeatures() async {
    final rows = await selectRows(
      'SELECT * FROM tracks ORDER BY added_at_ms DESC',
    );
    final tracks = <rust.CanonicalTrack>[];
    for (final row in rows) {
      tracks.add(await trackFromRow(row));
    }
    return (tracks: tracks, features: await trackFeatures());
  }

  /// Track ids played at least once since [sinceMs] (used by «played_recently» rules).
  Future<Set<String>> recentPlayedTrackIds({
    required int sinceMs,
    int limit = 5000,
  }) async {
    final safeLimit = limit.clamp(1, 100000);
    final rows = await selectRows(
      'SELECT DISTINCT track_id FROM play_history '
      'WHERE track_id IS NOT NULL AND started_at_ms >= ? LIMIT ?',
      [Variable<int>(sinceMs), Variable<int>(safeLimit)],
    );
    return rows.map((r) => r.read<String>('track_id')).toSet();
  }

  Future<void> addTrackToPlaylist(String playlistId, String trackId) async {
    final existing = await selectRows(
      'SELECT 1 FROM playlist_tracks WHERE playlist_id = ? AND track_id = ? LIMIT 1',
      [Variable<String>(playlistId), Variable<String>(trackId)],
    );
    if (existing.isNotEmpty) return;
    final rows = await selectRows(
      'SELECT COALESCE(MAX(position) + 1, 0) AS next FROM playlist_tracks WHERE playlist_id = ?',
      [Variable<String>(playlistId)],
    );
    final next = rows.first.read<int>('next');
    await customStatement(
      'INSERT INTO playlist_tracks(playlist_id, track_id, position, added_at_ms) VALUES (?,?,?,?)',
      [playlistId, trackId, next, _now()],
    );
    await customStatement(
      'UPDATE playlists SET updated_at_ms = ? WHERE id = ?',
      [_now(), playlistId],
    );
  }

  Future<List<String>> playlistTrackIds(String playlistId) async {
    final rows = await selectRows(
      'SELECT track_id FROM playlist_tracks WHERE playlist_id = ? ORDER BY position ASC',
      [Variable<String>(playlistId)],
    );
    return rows.map((r) => r.read<String>('track_id')).toList();
  }

  Future<bool> isFavorite(String trackId) async {
    final rows = await selectRows(
      'SELECT 1 FROM favorites WHERE track_id = ? LIMIT 1',
      [Variable<String>(trackId)],
    );
    return rows.isNotEmpty;
  }

  Future<List<String>> favoriteTrackIds() async {
    final rows = await selectRows(
      'SELECT track_id FROM favorites ORDER BY created_at_ms DESC',
    );
    return rows.map((r) => r.read<String>('track_id')).toList();
  }

  Future<bool> toggleFavorite(String trackId) async {
    if (await isFavorite(trackId)) {
      await customStatement('DELETE FROM favorites WHERE track_id = ?', [
        trackId,
      ]);
      return false;
    }
    await customStatement(
      'INSERT OR REPLACE INTO favorites(track_id, created_at_ms) VALUES (?,?)',
      [trackId, _now()],
    );
    return true;
  }

  Future<List<rust.CanonicalTrack>> tracksByIds(List<String> ids) async {
    final out = <rust.CanonicalTrack>[];
    for (final id in ids) {
      final rows = await selectRows(
        'SELECT * FROM tracks WHERE id = ? LIMIT 1',
        [Variable<String>(id)],
      );
      if (rows.isNotEmpty) out.add(await trackFromRow(rows.first));
    }
    return out;
  }

  // ---- play history / Wave ----------------------------------------------------------------
  Future<void> recordPlayEvent(rust.PlaybackHistoryEvent event) async {
    final trackId = event.trackId.isEmpty ? null : event.trackId;
    if (trackId != null) {
      final exists = await selectRows(
        'SELECT 1 FROM tracks WHERE id = ? LIMIT 1',
        [Variable<String>(trackId)],
      );
      if (exists.isEmpty) {
        await customStatement(
          'INSERT INTO play_history(track_id, started_at_ms, ms_played, completed, skipped_early, context) VALUES (NULL,?,?,?,?,?)',
          [
            event.startedAtMs.toInt(),
            event.msPlayed.toInt(),
            event.completed ? 1 : 0,
            event.skippedEarly ? 1 : 0,
            event.context,
          ],
        );
        return;
      }
    }
    await customStatement(
      'INSERT INTO play_history(track_id, started_at_ms, ms_played, completed, skipped_early, context) VALUES (?,?,?,?,?,?)',
      [
        trackId,
        event.startedAtMs.toInt(),
        event.msPlayed.toInt(),
        event.completed ? 1 : 0,
        event.skippedEarly ? 1 : 0,
        event.context,
      ],
    );
  }

  Future<List<rust.PlaybackHistoryEvent>> playHistory({int limit = 500}) async {
    final rows = await selectRows(
      'SELECT * FROM play_history ORDER BY started_at_ms DESC LIMIT ?',
      [Variable<int>(limit)],
    );
    return rows
        .map(
          (r) => rust.PlaybackHistoryEvent(
            trackId: r.readNullable<String>('track_id') ?? '',
            startedAtMs: r.read<int>('started_at_ms'),
            msPlayed: BigInt.from(r.read<int>('ms_played')),
            completed: r.read<int>('completed') == 1,
            skippedEarly: r.read<int>('skipped_early') == 1,
            context: r.read<String>('context'),
          ),
        )
        .toList();
  }

  /// Tracks that were played on the same month/day in previous years (current year excluded).
  /// Newest played year first, then most recent play; only tracks still present in `tracks`.
  Future<List<rust.CanonicalTrack>> onThisDayTracks({
    required int month,
    required int day,
    required int currentYear,
    int limit = 20,
  }) async {
    final safeLimit = limit.clamp(1, 200);
    final rows = await selectRows(
      "SELECT t.* FROM tracks t "
      "JOIN ("
      "SELECT h.track_id AS track_id, "
      "MAX(CAST(strftime('%Y', h.started_at_ms / 1000, 'unixepoch', 'localtime') AS INTEGER)) AS last_year, "
      "MAX(h.started_at_ms) AS last_ms "
      "FROM play_history h "
      "WHERE h.track_id IS NOT NULL "
      "AND CAST(strftime('%m', h.started_at_ms / 1000, 'unixepoch', 'localtime') AS INTEGER) = ? "
      "AND CAST(strftime('%d', h.started_at_ms / 1000, 'unixepoch', 'localtime') AS INTEGER) = ? "
      "AND CAST(strftime('%Y', h.started_at_ms / 1000, 'unixepoch', 'localtime') AS INTEGER) < ? "
      "GROUP BY h.track_id"
      ") ph ON ph.track_id = t.id "
      'ORDER BY ph.last_year DESC, ph.last_ms DESC LIMIT ?',
      [
        Variable<int>(month),
        Variable<int>(day),
        Variable<int>(currentYear),
        Variable<int>(safeLimit),
      ],
    );
    final tracks = <rust.CanonicalTrack>[];
    for (final row in rows) {
      tracks.add(await trackFromRow(row));
    }
    return tracks;
  }

  /// Most played tracks since [sinceMs] joined with stored track metadata.
  Future<List<DbTopTrack>> topTracksSince(int sinceMs, {int limit = 20}) async {
    final safeLimit = limit.clamp(1, 200);
    final rows = await selectRows(
      'SELECT h.track_id AS track_id, t.title AS title, t.artists_text AS artist, '
      'COUNT(*) AS play_count, COALESCE(SUM(h.ms_played), 0) AS total_ms '
      'FROM play_history h JOIN tracks t ON t.id = h.track_id '
      'WHERE h.track_id IS NOT NULL AND h.started_at_ms >= ? '
      'GROUP BY h.track_id '
      'ORDER BY play_count DESC, total_ms DESC, MAX(h.started_at_ms) DESC LIMIT ?',
      [Variable<int>(sinceMs), Variable<int>(safeLimit)],
    );
    return rows
        .map(
          (r) => DbTopTrack(
            trackId: r.read<String>('track_id'),
            title: r.read<String>('title'),
            artist: r.read<String>('artist'),
            playCount: r.read<int>('play_count'),
            totalMs: r.read<int>('total_ms'),
          ),
        )
        .toList();
  }

  /// Library tracks without any play event since [playedSinceMs] (oldest added first).
  Future<List<rust.CanonicalTrack>> forgottenTracks({
    required int playedSinceMs,
    int limit = 20,
  }) async {
    final safeLimit = limit.clamp(1, 200);
    final rows = await selectRows(
      'SELECT t.* FROM tracks t '
      'WHERE NOT EXISTS ('
      'SELECT 1 FROM play_history h WHERE h.track_id = t.id AND h.started_at_ms >= ?'
      ') ORDER BY t.added_at_ms ASC LIMIT ?',
      [Variable<int>(playedSinceMs), Variable<int>(safeLimit)],
    );
    final tracks = <rust.CanonicalTrack>[];
    for (final row in rows) {
      tracks.add(await trackFromRow(row));
    }
    return tracks;
  }

  Future<void> saveTasteWeights(
    String bucket,
    Map<String, double> weights,
  ) async {
    final now = _now();
    for (final entry in weights.entries) {
      final sep = entry.key.indexOf(':');
      final type = sep <= 0 ? 'track' : entry.key.substring(0, sep);
      final key = sep <= 0 ? entry.key : entry.key.substring(sep + 1);
      if (!const {'track', 'artist', 'genre', 'tag'}.contains(type)) continue;
      await customStatement(
        'INSERT INTO taste_time_weights(entity_type, entity_key, time_bucket, weight, updated_at_ms) '
        'VALUES (?,?,?,?,?) ON CONFLICT(entity_type, entity_key, time_bucket) '
        'DO UPDATE SET weight=excluded.weight, updated_at_ms=excluded.updated_at_ms',
        [type, key, bucket, entry.value, now],
      );
    }
  }

  // ---- ban list ---------------------------------------------------------------------------
  Future<void> addBan(String type, String key, {String? reason}) =>
      customStatement(
        'INSERT OR REPLACE INTO ban_list(entity_type, entity_key, reason, created_at_ms) VALUES (?,?,?,?)',
        [type, key, reason, _now()],
      );

  Future<void> removeBan(String type, String key) => customStatement(
    'DELETE FROM ban_list WHERE entity_type = ? AND entity_key = ?',
    [type, key],
  );

  Future<List<String>> banSummary() async {
    final rows = await selectRows(
      'SELECT entity_type, entity_key, reason FROM ban_list ORDER BY created_at_ms DESC',
    );
    return rows
        .map(
          (r) =>
              '${r.read<String>('entity_type')}:${r.read<String>('entity_key')}'
              '${r.readNullable<String>('reason') == null ? '' : ' — ${r.readNullable<String>('reason')}'}',
        )
        .toList();
  }

  /// Typed ban list rows (newest first) for the Global Ban List UI.
  Future<List<DbBanEntry>> banEntries() async {
    final rows = await selectRows(
      'SELECT entity_type, entity_key, reason FROM ban_list ORDER BY created_at_ms DESC',
    );
    return rows
        .map(
          (r) => DbBanEntry(
            type: r.read<String>('entity_type'),
            key: r.read<String>('entity_key'),
            reason: r.readNullable<String>('reason'),
          ),
        )
        .toList();
  }

  // ---- long-track resume ------------------------------------------------------------------
  Future<void> savePosition(
    String trackId,
    int positionMs,
    int durationMs,
  ) => customStatement(
    'INSERT INTO playback_positions(track_id, position_ms, duration_ms, updated_at_ms) VALUES (?,?,?,?) '
    'ON CONFLICT(track_id) DO UPDATE SET position_ms=excluded.position_ms, '
    'duration_ms=excluded.duration_ms, updated_at_ms=excluded.updated_at_ms',
    [trackId, positionMs, durationMs, _now()],
  );

  Future<DbPosition?> getPosition(String trackId) async {
    final rows = await selectRows(
      'SELECT position_ms, duration_ms FROM playback_positions WHERE track_id = ? LIMIT 1',
      [Variable<String>(trackId)],
    );
    if (rows.isEmpty) return null;
    return DbPosition(
      rows.first.read<int>('position_ms'),
      rows.first.read<int>('duration_ms'),
    );
  }

  // ---- lyrics / chords cache --------------------------------------------------------------
  Future<void> saveLyricsCache({
    required String trackKey,
    String? trackId,
    required String title,
    required String artist,
    required rust.LyricsPayload payload,
    String? rawLrc,
  }) => customStatement(
    'INSERT INTO lyrics_cache(track_key, track_id, title, artist, provider, plain, synced_json, language, raw_lrc, updated_at_ms) '
    'VALUES (?,?,?,?,?,?,?,?,?,?) ON CONFLICT(track_key) DO UPDATE SET provider=excluded.provider, '
    'plain=excluded.plain, synced_json=excluded.synced_json, language=excluded.language, '
    'raw_lrc=excluded.raw_lrc, updated_at_ms=excluded.updated_at_ms',
    [
      trackKey,
      trackId,
      title,
      artist,
      payload.provider,
      payload.plain,
      jsonEncode([
        for (final line in payload.synced)
          {'timestamp_ms': line.timestampMs.toInt(), 'text': line.text},
      ]),
      payload.language,
      rawLrc,
      _now(),
    ],
  );

  Future<rust.LyricsBundle?> loadLyricsCache(
    String trackKey, {
    String? translateTo,
  }) async {
    final rows = await selectRows(
      'SELECT * FROM lyrics_cache WHERE track_key = ? LIMIT 1',
      [Variable<String>(trackKey)],
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    final synced = (jsonDecode(r.read<String>('synced_json')) as List)
        .map(
          (e) => rust.LyricsLine(
            timestampMs: BigInt.from(
              ((e as Map)['timestamp_ms'] as num).toInt(),
            ),
            text: (e['text'] as String?) ?? '',
          ),
        )
        .toList();
    rust.LyricsPayload? translation;
    if (translateTo != null) {
      final tr = await selectRows(
        'SELECT provider, lines_json FROM lyrics_translations WHERE track_key = ? AND target_language = ?',
        [Variable<String>(trackKey), Variable<String>(translateTo)],
      );
      if (tr.isNotEmpty) {
        final lines = (jsonDecode(tr.first.read<String>('lines_json')) as List)
            .map(
              (e) => rust.LyricsLine(
                timestampMs: BigInt.from(
                  ((e as Map)['timestamp_ms'] as num).toInt(),
                ),
                text: (e['text'] as String?) ?? '',
              ),
            )
            .toList();
        translation = rust.LyricsPayload(
          provider: tr.first.read<String>('provider'),
          plain: lines.map((l) => l.text).join('\n'),
          synced: lines,
          language: translateTo,
        );
      }
    }
    return rust.LyricsBundle(
      lyrics: rust.LyricsPayload(
        provider: r.read<String>('provider'),
        plain: r.readNullable<String>('plain'),
        synced: synced,
        language: r.readNullable<String>('language'),
      ),
      translation: translation,
      attempts: const ['sqlite-cache'],
    );
  }

  Future<void> saveLyricsTranslation({
    required String trackKey,
    required String targetLanguage,
    required String provider,
    required List<rust.LyricsLine> lines,
  }) => customStatement(
    'INSERT INTO lyrics_translations(track_key, target_language, provider, lines_json, updated_at_ms) VALUES (?,?,?,?,?) '
    'ON CONFLICT(track_key, target_language) DO UPDATE SET provider=excluded.provider, '
    'lines_json=excluded.lines_json, updated_at_ms=excluded.updated_at_ms',
    [
      trackKey,
      targetLanguage,
      provider,
      jsonEncode([
        for (final line in lines)
          {'timestamp_ms': line.timestampMs.toInt(), 'text': line.text},
      ]),
      _now(),
    ],
  );

  Future<void> saveChordCache({
    required String trackKey,
    required String title,
    required String artist,
    String? originalKey,
    required String content,
    required String format,
    required String source,
  }) => customStatement(
    'INSERT INTO chords_cache(track_key, title, artist, original_key, content, format, source, updated_at_ms) '
    'VALUES (?,?,?,?,?,?,?,?) ON CONFLICT(track_key) DO UPDATE SET content=excluded.content, '
    'format=excluded.format, source=excluded.source, original_key=excluded.original_key, updated_at_ms=excluded.updated_at_ms',
    [trackKey, title, artist, originalKey, content, format, source, _now()],
  );

  Future<DbChord?> getChordCache(String trackKey) async {
    final rows = await selectRows(
      'SELECT * FROM chords_cache WHERE track_key = ? LIMIT 1',
      [Variable<String>(trackKey)],
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    return DbChord(
      title: r.read<String>('title'),
      artist: r.read<String>('artist'),
      originalKey: r.readNullable<String>('original_key'),
      content: r.read<String>('content'),
      format: r.read<String>('format'),
      source: r.read<String>('source'),
    );
  }

  // ---- downloads --------------------------------------------------------------------------
  Future<String> insertDownload({
    String? trackId,
    required String title,
    required List<String> artists,
    String? sourceId,
    String quality = 'auto',
    String format = 'auto',
    String status = 'pending',
  }) async {
    final id = _uuid.v4();
    final now = _now();
    await customStatement(
      'INSERT INTO downloads(id, track_id, title, artists_json, source_id, quality, format, status, '
      'progress_bytes, total_bytes, created_at_ms, updated_at_ms) VALUES (?,?,?,?,?,?,?,?,0,0,?,?)',
      [
        id,
        trackId,
        title,
        jsonEncode(artists),
        sourceId,
        quality,
        format,
        status,
        now,
        now,
      ],
    );
    return id;
  }

  Future<void> updateDownload(
    String id, {
    String? status,
    int? progressBytes,
    int? totalBytes,
    String? outputPath,
    String? error,
  }) => customStatement(
    'UPDATE downloads SET status = COALESCE(?, status), progress_bytes = COALESCE(?, progress_bytes), '
    'total_bytes = COALESCE(?, total_bytes), output_path = COALESCE(?, output_path), '
    'error = ?, updated_at_ms = ? WHERE id = ?',
    [status, progressBytes, totalBytes, outputPath, error, _now(), id],
  );

  Future<void> deleteDownload(String id) =>
      customStatement('DELETE FROM downloads WHERE id = ?', [id]);

  Future<List<DbDownload>> downloads() async {
    final rows = await selectRows(
      'SELECT * FROM downloads ORDER BY created_at_ms DESC',
    );
    return rows.map(_dbDownloadFromRow).toList();
  }

  // ---- Downloads 2.0 queue ------------------------------------------------------------------
  /// Inserts a queued `downloads` row (`pending`) or returns an existing active/completed row id
  /// for the same track (statuses pending / downloading / paused / done dedupe the enqueue).
  Future<String> enqueueDownloadRow({
    required rust.CanonicalTrack track,
    String quality = 'auto',
    String format = 'auto',
    String? sourceId,
  }) async {
    final existing = await selectRows(
      "SELECT id FROM downloads WHERE track_id = ? "
      "AND status IN ('pending', 'downloading', 'paused', 'done') "
      'ORDER BY created_at_ms DESC LIMIT 1',
      [Variable<String>(track.id)],
    );
    if (existing.isNotEmpty) return existing.first.read<String>('id');
    final id = _uuid.v4();
    final now = _now();
    final resolvedSource =
        sourceId ??
        (track.sourceHints.isEmpty ? null : track.sourceHints.keys.first);
    await customStatement(
      'INSERT INTO downloads(id, track_id, title, artists_json, source_id, quality, format, status, '
      'progress_bytes, total_bytes, created_at_ms, updated_at_ms) VALUES (?,?,?,?,?,?,?,?,0,0,?,?)',
      [
        id,
        track.id,
        track.title,
        jsonEncode(track.artists),
        resolvedSource,
        quality,
        format,
        'pending',
        now,
        now,
      ],
    );
    return id;
  }

  Future<List<DbDownload>> listDownloadRows() => downloads();

  Future<List<DbDownload>> pendingDownloadRows() async {
    final rows = await selectRows(
      "SELECT * FROM downloads WHERE status = 'pending' ORDER BY created_at_ms ASC",
    );
    return rows.map(_dbDownloadFromRow).toList();
  }

  Future<void> updateDownloadRow(
    String id, {
    String? status,
    int? progressBytes,
    int? totalBytes,
    String? outputPath,
    String? error,
  }) => customStatement(
    'UPDATE downloads SET status = COALESCE(?, status), progress_bytes = COALESCE(?, progress_bytes), '
    'total_bytes = COALESCE(?, total_bytes), output_path = COALESCE(?, output_path), '
    'error = ?, updated_at_ms = ? WHERE id = ?',
    [status, progressBytes, totalBytes, outputPath, error, _now(), id],
  );

  Future<void> deleteDownloadRow(String id) => deleteDownload(id);

  /// Marks downloads that were `downloading` before an app restart as `paused`.
  Future<int> resetInterruptedDownloads() => customUpdate(
    "UPDATE downloads SET status = 'paused', updated_at_ms = ? WHERE status = 'downloading'",
    variables: [Variable<int>(_now())],
  );

  Future<List<rust.CanonicalTrack>> tracksByAlbum(String album) async {
    final trimmed = album.trim();
    if (trimmed.isEmpty) return const [];
    final rows = await selectRows(
      'SELECT * FROM tracks WHERE album IS NOT NULL AND lower(trim(album)) = lower(?) '
      'ORDER BY track_number ASC, added_at_ms DESC',
      [Variable<String>(trimmed)],
    );
    final tracks = <rust.CanonicalTrack>[];
    for (final row in rows) {
      tracks.add(await trackFromRow(row));
    }
    return tracks;
  }

  Future<List<rust.CanonicalTrack>> playlistTracks(String playlistId) async {
    final ids = await playlistTrackIds(playlistId);
    if (ids.isEmpty) return const [];
    return tracksByIds(ids);
  }

  Future<List<rust.CanonicalTrack>> favoriteTracks() async {
    final rows = await selectRows(
      'SELECT t.* FROM tracks t JOIN favorites f ON f.track_id = t.id '
      'ORDER BY f.created_at_ms DESC',
    );
    final tracks = <rust.CanonicalTrack>[];
    for (final row in rows) {
      tracks.add(await trackFromRow(row));
    }
    return tracks;
  }

  Future<List<String>> libraryAlbums() async {
    final rows = await selectRows(
      "SELECT DISTINCT album FROM tracks "
      "WHERE album IS NOT NULL AND trim(album) <> '' "
      'ORDER BY album COLLATE NOCASE ASC',
    );
    return rows.map((r) => r.read<String>('album')).toList();
  }

  // ---- radio ------------------------------------------------------------------------------
  Future<int> startRadioHistory(String stationId) async {
    final now = _now();
    await customStatement(
      'INSERT INTO radio_history(station_id, started_at_ms) VALUES (?,?)',
      [stationId, now],
    );
    final rows = await selectRows('SELECT last_insert_rowid() AS id');
    return rows.first.read<int>('id');
  }

  Future<void> finishRadioHistory(int id, {String? recordingPath}) =>
      customStatement(
        'UPDATE radio_history SET ended_at_ms = ?, recording_path = COALESCE(?, recording_path) WHERE id = ?',
        [_now(), recordingPath, id],
      );

  /// Typed radio history rows (newest first) used by the History filter chips.
  Future<List<DbRadioHistoryEntry>> radioHistoryEntries({
    int limit = 50,
  }) async {
    final safeLimit = limit.clamp(1, 500);
    final rows = await selectRows(
      'SELECT id, station_id, started_at_ms, ended_at_ms, recording_path '
      'FROM radio_history ORDER BY started_at_ms DESC LIMIT ?',
      [Variable<int>(safeLimit)],
    );
    return rows
        .map(
          (r) => DbRadioHistoryEntry(
            id: r.read<int>('id'),
            stationId: r.read<String>('station_id'),
            startedAtMs: r.read<int>('started_at_ms'),
            endedAtMs: r.readNullable<int>('ended_at_ms'),
            recordingPath: r.readNullable<String>('recording_path'),
          ),
        )
        .toList();
  }

  /// Resolves a single saved/custom radio station by id, or `null` when unknown.
  Future<rust.RadioStation?> radioStationById(String stationId) async {
    final rows = await selectRows(
      'SELECT * FROM radio_stations WHERE id = ? LIMIT 1',
      [Variable<String>(stationId)],
    );
    return rows.isEmpty ? null : _radioStationFromRow(rows.first);
  }

  Future<List<String>> radioHistory() async {
    final rows = await selectRows(
      'SELECT station_id, started_at_ms, ended_at_ms, recording_path FROM radio_history '
      'ORDER BY started_at_ms DESC LIMIT 100',
    );
    return rows
        .map(
          (r) =>
              '${r.read<String>('station_id')} @ ${r.read<int>('started_at_ms')}'
              '${r.readNullable<String>('recording_path') == null ? '' : ' → ${r.readNullable<String>('recording_path')}'}',
        )
        .toList();
  }

  Future<void> addNowPlaying({
    required String title,
    String? artist,
    String source = 'radio',
    Map<String, dynamic> metadata = const {},
  }) => customStatement(
    'INSERT INTO now_playing_log(title, artist, source, recognized_at_ms, metadata_json) VALUES (?,?,?,?,?)',
    [title, artist, source, _now(), jsonEncode(metadata)],
  );

  Future<List<String>> nowPlayingLog({int limit = 100}) async {
    final rows = await selectRows(
      'SELECT title, artist, source, recognized_at_ms FROM now_playing_log '
      'ORDER BY recognized_at_ms DESC LIMIT ?',
      [Variable<int>(limit)],
    );
    return rows.map((r) {
      final artist = r.readNullable<String>('artist');
      return '${artist == null ? '' : '$artist — '}${r.read<String>('title')} '
          '(${r.read<String>('source')}, ${r.read<int>('recognized_at_ms')})';
    }).toList();
  }

  // ---- alarms / DSP profiles / features / import / sync / releases ------------------------
  Future<String> saveAlarm({
    String? id,
    required String label,
    required int hour,
    required int minute,
    int daysMask = 127,
    String sourceType = 'wave',
    String? sourceRef,
    int fadeSeconds = 60,
    bool enabled = true,
  }) async {
    final alarmId = id ?? _uuid.v4();
    await customStatement(
      'INSERT INTO alarms(id, label, hour, minute, days_mask, source_type, source_ref, fade_seconds, enabled) '
      'VALUES (?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET label=excluded.label, hour=excluded.hour, '
      'minute=excluded.minute, days_mask=excluded.days_mask, source_type=excluded.source_type, '
      'source_ref=excluded.source_ref, fade_seconds=excluded.fade_seconds, enabled=excluded.enabled',
      [
        alarmId,
        label,
        hour,
        minute,
        daysMask,
        sourceType,
        sourceRef,
        fadeSeconds,
        enabled ? 1 : 0,
      ],
    );
    return alarmId;
  }

  Future<List<DbAlarm>> alarms() async {
    final rows = await selectRows(
      'SELECT * FROM alarms ORDER BY hour ASC, minute ASC',
    );
    return rows
        .map(
          (r) => DbAlarm(
            id: r.read<String>('id'),
            label: r.read<String>('label'),
            hour: r.read<int>('hour'),
            minute: r.read<int>('minute'),
            daysMask: r.read<int>('days_mask'),
            sourceType: r.read<String>('source_type'),
            sourceRef: r.readNullable<String>('source_ref'),
            fadeSeconds: r.read<int>('fade_seconds'),
            enabled: r.read<int>('enabled') == 1,
            lastFiredDate: r.readNullable<String>('last_fired_date'),
          ),
        )
        .toList();
  }

  Future<void> deleteAlarm(String id) =>
      customStatement('DELETE FROM alarms WHERE id = ?', [id]);

  Future<void> markAlarmFired(String id, String date) => customStatement(
    'UPDATE alarms SET last_fired_date = ? WHERE id = ?',
    [date, id],
  );

  Future<void> saveDspProfile(DbDspProfile profile) => customStatement(
    'INSERT INTO output_dsp_profiles(device_id, preset_id, auto_eq_model, replay_gain_target_lufs, '
    'drc_enabled, crossfade_ms, bit_perfect, updated_at_ms) VALUES (?,?,?,?,?,?,?,?) '
    'ON CONFLICT(device_id) DO UPDATE SET preset_id=excluded.preset_id, auto_eq_model=excluded.auto_eq_model, '
    'replay_gain_target_lufs=excluded.replay_gain_target_lufs, drc_enabled=excluded.drc_enabled, '
    'crossfade_ms=excluded.crossfade_ms, bit_perfect=excluded.bit_perfect, updated_at_ms=excluded.updated_at_ms',
    [
      profile.deviceId,
      profile.presetId,
      profile.autoEqModel,
      profile.replayGainTargetLufs,
      profile.drcEnabled ? 1 : 0,
      profile.crossfadeMs,
      profile.bitPerfect ? 1 : 0,
      _now(),
    ],
  );

  Future<DbDspProfile?> dspProfile(String deviceId) async {
    final rows = await selectRows(
      'SELECT * FROM output_dsp_profiles WHERE device_id = ? LIMIT 1',
      [Variable<String>(deviceId)],
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    return DbDspProfile(
      deviceId: r.read<String>('device_id'),
      presetId: r.readNullable<String>('preset_id'),
      autoEqModel: r.readNullable<String>('auto_eq_model'),
      replayGainTargetLufs: r.read<double>('replay_gain_target_lufs'),
      drcEnabled: r.read<int>('drc_enabled') == 1,
      crossfadeMs: r.read<int>('crossfade_ms'),
      bitPerfect: r.read<int>('bit_perfect') == 1,
    );
  }

  Future<void> saveImportJob({
    required String source,
    required String input,
    required String status,
    required int total,
    required int matched,
    required String reportJson,
  }) => customStatement(
    'INSERT INTO import_jobs(id, source, input, status, total_items, matched_items, report_json, created_at_ms, updated_at_ms) '
    'VALUES (?,?,?,?,?,?,?,?,?)',
    [
      _uuid.v4(),
      source,
      input,
      status,
      total,
      matched,
      reportJson,
      _now(),
      _now(),
    ],
  );

  Future<void> saveFeatures(
    String trackId, {
    double? bpm,
    String? camelot,
    double? energy,
  }) => customStatement(
    'INSERT INTO track_features(track_id, bpm, camelot, energy, analyzed_at_ms) VALUES (?,?,?,?,?) '
    'ON CONFLICT(track_id) DO UPDATE SET bpm=excluded.bpm, camelot=excluded.camelot, '
    'energy=excluded.energy, analyzed_at_ms=excluded.analyzed_at_ms',
    [trackId, bpm, camelot, energy, _now()],
  );

  Future<void> upsertSyncDocument(
    String collection,
    String entityId,
    String payloadJson, {
    int? updatedAtMs,
    bool deleted = false,
  }) => customStatement(
    'INSERT INTO sync_documents(collection, entity_id, payload_json, updated_at_ms, deleted) VALUES (?,?,?,?,?) '
    'ON CONFLICT(collection, entity_id) DO UPDATE SET payload_json=excluded.payload_json, '
    'updated_at_ms=excluded.updated_at_ms, deleted=excluded.deleted',
    [collection, entityId, payloadJson, updatedAtMs ?? _now(), deleted ? 1 : 0],
  );

  Future<List<rust.SyncDocument>> syncDocuments() async {
    final rows = await selectRows('SELECT * FROM sync_documents');
    return rows
        .map(
          (r) => rust.SyncDocument(
            collection: r.read<String>('collection'),
            entityId: r.read<String>('entity_id'),
            payloadJson: r.read<String>('payload_json'),
            updatedAtMs: r.read<int>('updated_at_ms'),
            deleted: r.read<int>('deleted') == 1,
          ),
        )
        .toList();
  }

  /// Derives sync documents from the live library tables (playlists with ordered tracks,
  /// favorites and the theme setting) using their persisted timestamps. Deterministic
  /// ordering and JSON key order keep content digests stable across runs.
  Future<List<rust.SyncDocument>> collectLocalSyncDocuments() async {
    final docs = <rust.SyncDocument>[];
    final playlistRows = await selectRows(
      'SELECT id, name, description, is_smart, smart_rules_json, updated_at_ms '
      'FROM playlists ORDER BY id ASC',
    );
    for (final row in playlistRows) {
      final id = row.read<String>('id');
      final updatedAt = row.read<int>('updated_at_ms');
      final trackRows = await selectRows(
        'SELECT track_id, position, added_at_ms FROM playlist_tracks '
        'WHERE playlist_id = ? ORDER BY position ASC, track_id ASC',
        [Variable<String>(id)],
      );
      final payload = <String, Object?>{
        'id': id,
        'name': row.read<String>('name'),
        'description': row.readNullable<String>('description'),
        'is_smart': row.read<int>('is_smart') == 1,
        'smart_rules_json': row.readNullable<String>('smart_rules_json'),
        'updated_at_ms': updatedAt,
        'tracks': [
          for (final track in trackRows)
            {
              'track_id': track.read<String>('track_id'),
              'position': track.read<int>('position'),
              'added_at_ms': track.read<int>('added_at_ms'),
            },
        ],
      };
      docs.add(
        rust.SyncDocument(
          collection: 'playlists',
          entityId: id,
          payloadJson: jsonEncode(payload),
          updatedAtMs: updatedAt,
          deleted: false,
        ),
      );
    }
    final favoriteRows = await selectRows(
      'SELECT track_id, created_at_ms FROM favorites ORDER BY track_id ASC',
    );
    for (final row in favoriteRows) {
      final trackId = row.read<String>('track_id');
      final createdAt = row.read<int>('created_at_ms');
      docs.add(
        rust.SyncDocument(
          collection: 'favorites',
          entityId: trackId,
          payloadJson: jsonEncode({
            'track_id': trackId,
            'created_at_ms': createdAt,
          }),
          updatedAtMs: createdAt,
          deleted: false,
        ),
      );
    }
    String? themePayload;
    var themeUpdatedAt = 0;
    final themeRows = await selectRows(
      "SELECT value_json, updated_at_ms FROM settings WHERE key = 'theme' LIMIT 1",
    );
    if (themeRows.isNotEmpty) {
      themePayload = themeRows.first.read<String>('value_json');
      themeUpdatedAt = themeRows.first.read<int>('updated_at_ms');
    } else {
      final appRows = await selectRows(
        "SELECT value_json, updated_at_ms FROM settings WHERE key = 'app.settings' LIMIT 1",
      );
      if (appRows.isNotEmpty) {
        try {
          final decoded = jsonDecode(appRows.first.read<String>('value_json'));
          if (decoded is Map && decoded['themeMode'] is String) {
            themePayload = jsonEncode({'value': decoded['themeMode']});
            themeUpdatedAt = appRows.first.read<int>('updated_at_ms');
          }
        } catch (_) {
          // Malformed app.settings JSON does not expose a theme sync document.
          themePayload = null;
        }
      }
    }
    if (themePayload != null) {
      docs.add(
        rust.SyncDocument(
          collection: 'settings',
          entityId: 'theme',
          payloadJson: themePayload,
          updatedAtMs: themeUpdatedAt,
          deleted: false,
        ),
      );
    }
    return docs;
  }

  /// Upserts a synced playlist (LWW by `updated_at_ms`) and, when it wins, replaces its
  /// ordered track list with track ids that exist locally (missing foreign keys are skipped).
  Future<bool> applySyncedPlaylist({
    required String id,
    required String name,
    String? description,
    required bool isSmart,
    String? smartRulesJson,
    required int updatedAtMs,
    List<({String trackId, int position, int addedAtMs})>? tracks,
  }) async {
    final changed = await customUpdate(
      'INSERT INTO playlists(id, name, description, is_smart, smart_rules_json, created_at_ms, updated_at_ms) '
      'VALUES (?,?,?,?,?,?,?) '
      'ON CONFLICT(id) DO UPDATE SET name=excluded.name, description=excluded.description, '
      'is_smart=excluded.is_smart, smart_rules_json=excluded.smart_rules_json, '
      'updated_at_ms=excluded.updated_at_ms '
      'WHERE excluded.updated_at_ms >= playlists.updated_at_ms',
      variables: [
        Variable<String>(id),
        Variable<String>(name),
        Variable<String>(description),
        Variable<int>(isSmart ? 1 : 0),
        Variable<String>(smartRulesJson),
        Variable<int>(updatedAtMs),
        Variable<int>(updatedAtMs),
      ],
    );
    if (changed <= 0 || tracks == null) return changed > 0;
    await customStatement('DELETE FROM playlist_tracks WHERE playlist_id = ?', [
      id,
    ]);
    final ordered = [...tracks]
      ..sort((a, b) {
        final byPosition = a.position.compareTo(b.position);
        return byPosition != 0 ? byPosition : a.trackId.compareTo(b.trackId);
      });
    var position = 0;
    for (final entry in ordered) {
      final existing = await selectRows(
        'SELECT 1 FROM tracks WHERE id = ? LIMIT 1',
        [Variable<String>(entry.trackId)],
      );
      if (existing.isEmpty) continue;
      await customStatement(
        'INSERT OR IGNORE INTO playlist_tracks(playlist_id, track_id, position, added_at_ms) '
        'VALUES (?,?,?,?)',
        [id, entry.trackId, position, entry.addedAtMs],
      );
      position++;
    }
    return true;
  }

  /// Deletes a synced playlist together with its ordered track rows.
  Future<void> deleteSyncedPlaylist(String id) async {
    await customStatement('DELETE FROM playlist_tracks WHERE playlist_id = ?', [
      id,
    ]);
    await customStatement('DELETE FROM playlists WHERE id = ?', [id]);
  }

  /// Upserts a synced favorite when its track exists locally (LWW by `created_at_ms`).
  Future<bool> applySyncedFavorite({
    required String trackId,
    required int createdAtMs,
  }) async {
    final existing = await selectRows(
      'SELECT 1 FROM tracks WHERE id = ? LIMIT 1',
      [Variable<String>(trackId)],
    );
    if (existing.isEmpty) return false;
    final changed = await customUpdate(
      'INSERT INTO favorites(track_id, created_at_ms) VALUES (?,?) '
      'ON CONFLICT(track_id) DO UPDATE SET created_at_ms=excluded.created_at_ms '
      'WHERE excluded.created_at_ms >= favorites.created_at_ms',
      variables: [Variable<String>(trackId), Variable<int>(createdAtMs)],
    );
    return changed > 0;
  }

  /// Deletes a synced favorite row.
  Future<void> deleteSyncedFavorite(String trackId) =>
      customStatement('DELETE FROM favorites WHERE track_id = ?', [trackId]);

  /// Newest `updated_at_ms` among local sync documents, or `0` when the queue is empty.
  Future<int> latestSyncDocumentUpdatedAtMs() async {
    final rows = await selectRows(
      'SELECT COALESCE(MAX(updated_at_ms), 0) AS max_ms FROM sync_documents',
    );
    return rows.first.read<int>('max_ms');
  }

  /// Number of local sync documents (used together with [latestSyncDocumentUpdatedAtMs]
  /// to detect local changes without instrumenting every writer).
  Future<int> latestSyncDocumentCount() async {
    final rows = await selectRows('SELECT COUNT(*) AS c FROM sync_documents');
    return rows.first.read<int>('c');
  }

  Future<void> addSyncPeer(
    String name, {
    String? address,
    String? fingerprint,
  }) async {
    final normalizedAddress = address?.trim();
    if (normalizedAddress != null && normalizedAddress.isNotEmpty) {
      final existing = await syncPeerByAddress(normalizedAddress);
      if (existing != null) {
        await customStatement(
          'UPDATE sync_peers SET name=?, fingerprint=?, last_sync_at_ms=? WHERE id=?',
          [name, fingerprint, _now(), existing['id'] as String],
        );
        return;
      }
    }
    await customStatement(
      'INSERT INTO sync_peers(id, name, address, fingerprint, last_sync_at_ms, created_at_ms) '
      'VALUES (?,?,?,?,?,?)',
      [_uuid.v4(), name, normalizedAddress, fingerprint, _now(), _now()],
    );
  }

  /// Returns a stored sync/LAN peer by its `address`, or `null` when unknown.
  Future<Map<String, dynamic>?> syncPeerByAddress(String address) async {
    final rows = await selectRows(
      'SELECT id, name, address, fingerprint, last_sync_at_ms, created_at_ms '
      'FROM sync_peers WHERE address = ? ORDER BY created_at_ms DESC LIMIT 1',
      [Variable<String>(address.trim())],
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    return {
      'id': row.read<String>('id'),
      'name': row.read<String>('name'),
      'address': row.readNullable<String>('address'),
      'fingerprint': row.readNullable<String>('fingerprint'),
      'last_sync_at_ms': row.readNullable<int>('last_sync_at_ms'),
      'created_at_ms': row.read<int>('created_at_ms'),
    };
  }

  /// Lists known sync/LAN peers (newest first) for the device management UI.
  Future<List<Map<String, dynamic>>> syncPeers() async {
    final rows = await selectRows(
      'SELECT id, name, address, fingerprint, last_sync_at_ms, created_at_ms '
      'FROM sync_peers ORDER BY created_at_ms DESC',
    );
    return [
      for (final row in rows)
        {
          'id': row.read<String>('id'),
          'name': row.read<String>('name'),
          'address': row.readNullable<String>('address'),
          'fingerprint': row.readNullable<String>('fingerprint'),
          'last_sync_at_ms': row.readNullable<int>('last_sync_at_ms'),
          'created_at_ms': row.read<int>('created_at_ms'),
        },
    ];
  }

  /// Revokes a stored peer (device) by address; returns true when a row was removed.
  Future<bool> deleteSyncPeerByAddress(String address) async {
    final existing = await syncPeerByAddress(address);
    if (existing == null) return false;
    await customStatement('DELETE FROM sync_peers WHERE id = ?', [
      existing['id'] as String,
    ]);
    return true;
  }

  Future<void> addTrackedArtist(
    String displayName, {
    String? sourceId,
    String? externalId,
  }) => customStatement(
    'INSERT OR IGNORE INTO tracked_artists(artist_key, display_name, external_id, source_id, created_at_ms) '
    'VALUES (?,?,?,?,?)',
    [
      displayName.toLowerCase().trim(),
      displayName,
      externalId,
      sourceId,
      _now(),
    ],
  );

  Future<void> saveReleaseReleases(
    List<rust.ArtistRelease> releases,
    String artistKey,
  ) async {
    for (final rel in releases) {
      await customStatement(
        'INSERT OR IGNORE INTO release_radar(id, artist_key, title, album, release_date, cover_url, source_id, remote_id, discovered_at_ms) '
        'VALUES (?,?,?,?,?,?,?,?,?)',
        [
          '${rel.sourceId}:${rel.remoteId}',
          artistKey,
          rel.title,
          rel.album,
          rel.releaseDate,
          rel.coverUrl,
          rel.sourceId,
          rel.remoteId,
          _now(),
        ],
      );
    }
    await customStatement(
      'UPDATE tracked_artists SET last_checked_at_ms = ? WHERE artist_key = ?',
      [_now(), artistKey],
    );
  }

  Future<List<Map<String, Object?>>> releaseRadar({int limit = 100}) async {
    final rows = await selectRows(
      'SELECT id, artist_key, title, album, release_date, cover_url, source_id, remote_id, seen '
      'FROM release_radar ORDER BY release_date DESC, discovered_at_ms DESC LIMIT ?',
      [Variable<int>(limit)],
    );
    return rows
        .map(
          (r) => <String, Object?>{
            'id': r.read<String>('id'),
            'artist_key': r.read<String>('artist_key'),
            'title': r.read<String>('title'),
            'album': r.readNullable<String>('album'),
            'release_date': r.readNullable<String>('release_date'),
            'cover_url': r.readNullable<String>('cover_url'),
            'source_id': r.readNullable<String>('source_id'),
            'remote_id': r.readNullable<String>('remote_id'),
            'seen': r.read<int>('seen') == 1,
          },
        )
        .toList();
  }

  Future<List<String>> trackedArtists() async {
    final rows = await selectRows(
      'SELECT display_name FROM tracked_artists ORDER BY display_name COLLATE NOCASE',
    );
    return rows.map((r) => r.read<String>('display_name')).toList();
  }

  // ---- radio stations / recordings ---------------------------------------------------------
  Future<List<rust.RadioStation>> savedRadioStations() async {
    final rows = await selectRows(
      'SELECT * FROM radio_stations ORDER BY is_favorite DESC, name COLLATE NOCASE',
    );
    return rows.map(_radioStationFromRow).toList();
  }

  rust.RadioStation _radioStationFromRow(QueryRow r) {
    final route = switch (r.read<String>('region_route')) {
      'DirectRF' => rust.RegionRoute.directRf,
      'ProxyEU' => rust.RegionRoute.proxyEu,
      _ => rust.RegionRoute.auto,
    };
    final tags = (jsonDecode(r.read<String>('tags_json')) as List)
        .map((e) => e.toString())
        .toList();
    return rust.RadioStation(
      id: r.read<String>('id'),
      name: r.read<String>('name'),
      streamUrl: r.read<String>('stream_url'),
      homepage: r.readNullable<String>('homepage'),
      faviconUrl: r.readNullable<String>('favicon_url'),
      countryCode: r.read<String>('country_code'),
      tags: tags,
      codec: r.read<String>('codec'),
      bitrateKbps: r.read<int>('bitrate_kbps'),
      regionRoute: route,
      isCustom: r.read<int>('is_custom') == 1,
    );
  }

  Future<void> upsertRadioStation(rust.RadioStation station) => customStatement(
    'INSERT INTO radio_stations(id, name, stream_url, homepage, favicon_url, country_code, tags_json, '
    'codec, bitrate_kbps, region_route, is_custom, is_favorite, created_at_ms, updated_at_ms) '
    'VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name, '
    'stream_url=excluded.stream_url, homepage=excluded.homepage, favicon_url=excluded.favicon_url, '
    'country_code=excluded.country_code, tags_json=excluded.tags_json, codec=excluded.codec, '
    'bitrate_kbps=excluded.bitrate_kbps, region_route=excluded.region_route, '
    'is_custom=excluded.is_custom, updated_at_ms=excluded.updated_at_ms',
    [
      station.id,
      station.name,
      station.streamUrl,
      station.homepage,
      station.faviconUrl,
      station.countryCode,
      jsonEncode(station.tags),
      station.codec,
      station.bitrateKbps,
      switch (station.regionRoute) {
        rust.RegionRoute.directRf => 'DirectRF',
        rust.RegionRoute.proxyEu => 'ProxyEU',
        rust.RegionRoute.auto => 'Auto',
      },
      station.isCustom ? 1 : 0,
      0,
      _now(),
      _now(),
    ],
  );

  Future<bool> toggleRadioFavorite(String stationId) async {
    final rows = await selectRows(
      'SELECT is_favorite FROM radio_stations WHERE id = ? LIMIT 1',
      [Variable<String>(stationId)],
    );
    if (rows.isEmpty) return false;
    final next = rows.first.read<int>('is_favorite') == 1 ? 0 : 1;
    await customStatement(
      'UPDATE radio_stations SET is_favorite = ?, updated_at_ms = ? WHERE id = ?',
      [next, _now(), stationId],
    );
    return next == 1;
  }

  Future<List<String>> favoriteRadioIds() async {
    final rows = await selectRows(
      'SELECT id FROM radio_stations WHERE is_favorite = 1 ORDER BY name COLLATE NOCASE',
    );
    return rows.map((r) => r.read<String>('id')).toList();
  }

  Future<void> deleteCustomRadio(String stationId) => customStatement(
    'DELETE FROM radio_stations WHERE id = ? AND is_custom = 1',
    [stationId],
  );

  Future<void> saveRadioRecording({
    required String stationId,
    required String path,
    required int startedAtMs,
    int? endedAtMs,
    int sizeBytes = 0,
    String format = 'stream',
  }) => customStatement(
    'INSERT OR REPLACE INTO radio_recordings(id, station_id, path, started_at_ms, ended_at_ms, size_bytes, format) '
    'VALUES (?,?,?,?,?,?,?)',
    [
      '$stationId-$startedAtMs',
      stationId,
      path,
      startedAtMs,
      endedAtMs,
      sizeBytes,
      format,
    ],
  );

  // ---- Taste / bans / features -------------------------------------------------------------
  Future<Map<String, double>> tasteWeightsForBucket(String bucket) async {
    final rows = await selectRows(
      'SELECT entity_type, entity_key, weight FROM taste_time_weights WHERE time_bucket = ?',
      [Variable<String>(bucket)],
    );
    return {
      for (final r in rows)
        '${r.read<String>('entity_type')}:${r.read<String>('entity_key')}': r
            .read<double>('weight'),
    };
  }

  Future<Map<String, double>> allTasteWeights() async {
    final rows = await selectRows(
      'SELECT entity_type, entity_key, SUM(weight) AS total FROM taste_time_weights GROUP BY entity_type, entity_key',
    );
    return {
      for (final r in rows)
        '${r.read<String>('entity_type')}:${r.read<String>('entity_key')}': r
            .read<double>('total'),
    };
  }

  Future<List<String>> bannedWaveKeys() async {
    final rows = await selectRows(
      'SELECT entity_type, entity_key FROM ban_list ORDER BY created_at_ms DESC',
    );
    return rows
        .map(
          (r) =>
              '${r.read<String>('entity_type')}:${r.read<String>('entity_key')}',
        )
        .toList();
  }

  Future<Map<String, rust.TrackFeatures>> trackFeatures() async {
    final rows = await selectRows('SELECT * FROM track_features');
    return {
      for (final r in rows)
        r.read<String>('track_id'): rust.TrackFeatures(
          bpm: r.readNullable<double>('bpm'),
          camelot: r.readNullable<String>('camelot'),
          energy: r.readNullable<double>('energy'),
        ),
    };
  }

  // ---- Sprint 5-7 extensions (clips, chapters, EQ presets, autoEQ cache, now-playing) ------
  Future<String> saveClip({
    String? id,
    String? trackId,
    required String title,
    String? sourcePath,
    String? videoUrl,
    int startMs = 0,
    int? endMs,
    String? coverUrl,
  }) async {
    final clipId = id ?? _uuid.v4();
    final now = _now();
    await customStatement(
      'INSERT INTO clips(id, track_id, title, source_path, video_url, start_ms, end_ms, cover_url, '
      'created_at_ms, updated_at_ms) VALUES (?,?,?,?,?,?,?,?,?,?) '
      'ON CONFLICT(id) DO UPDATE SET title=excluded.title, source_path=excluded.source_path, '
      'video_url=excluded.video_url, start_ms=excluded.start_ms, end_ms=excluded.end_ms, '
      'cover_url=excluded.cover_url, updated_at_ms=excluded.updated_at_ms',
      [
        clipId,
        trackId,
        title,
        sourcePath,
        videoUrl,
        startMs,
        endMs,
        coverUrl,
        now,
        now,
      ],
    );
    return clipId;
  }

  Future<List<DbClip>> clips() async {
    final rows = await selectRows(
      'SELECT * FROM clips ORDER BY created_at_ms DESC',
    );
    return rows
        .map(
          (r) => DbClip(
            id: r.read<String>('id'),
            trackId: r.readNullable<String>('track_id'),
            title: r.read<String>('title'),
            sourcePath: r.readNullable<String>('source_path'),
            videoUrl: r.readNullable<String>('video_url'),
            startMs: r.read<int>('start_ms'),
            endMs: r.readNullable<int>('end_ms'),
            coverUrl: r.readNullable<String>('cover_url'),
            createdAtMs: r.read<int>('created_at_ms'),
          ),
        )
        .toList();
  }

  Future<void> deleteClip(String id) =>
      customStatement('DELETE FROM clips WHERE id = ?', [id]);

  Future<void> saveChapter({
    required String trackId,
    required String title,
    required int startMs,
    int? endMs,
  }) => customStatement(
    'INSERT INTO track_chapters(track_id, title, start_ms, end_ms) VALUES (?,?,?,?)',
    [trackId, title, startMs, endMs],
  );

  Future<void> replaceChapters(
    String trackId,
    List<({String title, int startMs, int? endMs})> chapters,
  ) async {
    await customStatement('DELETE FROM track_chapters WHERE track_id = ?', [
      trackId,
    ]);
    for (final c in chapters) {
      await saveChapter(
        trackId: trackId,
        title: c.title,
        startMs: c.startMs,
        endMs: c.endMs,
      );
    }
  }

  Future<List<DbChapter>> chapters(String trackId) async {
    final rows = await selectRows(
      'SELECT * FROM track_chapters WHERE track_id = ? ORDER BY start_ms ASC',
      [Variable<String>(trackId)],
    );
    return rows
        .map(
          (r) => DbChapter(
            id: r.read<int>('id'),
            trackId: r.read<String>('track_id'),
            title: r.read<String>('title'),
            startMs: r.read<int>('start_ms'),
            endMs: r.readNullable<int>('end_ms'),
          ),
        )
        .toList();
  }

  Future<void> saveEqPreset({
    String? id,
    required String name,
    required String bandsJson,
    String? outputDeviceId,
  }) async {
    var presetId = id;
    if (presetId == null) {
      final rows = await selectRows(
        'SELECT id FROM eq_presets WHERE name = ? LIMIT 1',
        [Variable<String>(name)],
      );
      presetId = rows.isEmpty ? _uuid.v4() : rows.first.read<String>('id');
    }
    await customStatement(
      'INSERT INTO eq_presets(id, name, bands_json, output_device_id, created_at_ms, updated_at_ms) '
      'VALUES (?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name, '
      'bands_json=excluded.bands_json, output_device_id=excluded.output_device_id, '
      'updated_at_ms=excluded.updated_at_ms',
      [presetId, name, bandsJson, outputDeviceId, _now(), _now()],
    );
  }

  Future<List<DbEqPreset>> eqPresets() async {
    final rows = await selectRows(
      'SELECT * FROM eq_presets ORDER BY created_at_ms ASC',
    );
    return rows
        .map(
          (r) => DbEqPreset(
            id: r.read<String>('id'),
            name: r.read<String>('name'),
            bandsJson: r.read<String>('bands_json'),
            outputDeviceId: r.readNullable<String>('output_device_id'),
          ),
        )
        .toList();
  }

  Future<void> saveAutoEqCache({
    required String modelId,
    required String name,
    required String source,
    required String bandsJson,
  }) => customStatement(
    'INSERT INTO auto_eq_cache(model_id, name, source, bands_json, updated_at_ms) VALUES (?,?,?,?,?) '
    'ON CONFLICT(model_id) DO UPDATE SET name=excluded.name, source=excluded.source, '
    'bands_json=excluded.bands_json, updated_at_ms=excluded.updated_at_ms',
    [modelId, name, source, bandsJson, _now()],
  );

  Future<String?> autoEqCache(String modelId) async {
    final rows = await selectRows(
      'SELECT bands_json FROM auto_eq_cache WHERE model_id = ? LIMIT 1',
      [Variable<String>(modelId)],
    );
    return rows.isEmpty ? null : rows.first.read<String>('bands_json');
  }

  Future<List<DbNowPlaying>> nowPlayingEntries({int limit = 100}) async {
    final rows = await selectRows(
      'SELECT title, artist, source, recognized_at_ms, metadata_json FROM now_playing_log '
      'ORDER BY recognized_at_ms DESC LIMIT ?',
      [Variable<int>(limit)],
    );
    return rows
        .map(
          (r) => DbNowPlaying(
            title: r.read<String>('title'),
            artist: r.readNullable<String>('artist'),
            source: r.read<String>('source'),
            recognizedAtMs: r.read<int>('recognized_at_ms'),
            metadataJson: r.read<String>('metadata_json'),
          ),
        )
        .toList();
  }

  Future<void> saveTrackSearchCache({
    required String trackKey,
    required String title,
    required String artist,
    int? updatedAtMs,
  }) => customStatement(
    'INSERT INTO track_search_cache(track_key, title, artist, updated_at_ms) VALUES (?,?,?,?) '
    'ON CONFLICT(track_key) DO UPDATE SET title=excluded.title, artist=excluded.artist, '
    'updated_at_ms=excluded.updated_at_ms',
    [trackKey, title, artist, updatedAtMs ?? _now()],
  );

  /// Reads cached search titles within [ttlMs] (default 7 days), newest first.
  Future<List<DbTrackSearchCacheEntry>> trackSearchCache({
    String query = '',
    int limit = 20,
    int ttlMs = kTrackSearchCacheTtlMs,
  }) async {
    final safeLimit = limit.clamp(1, 200);
    final cutoff = _now() - (ttlMs < 0 ? 0 : ttlMs);
    final trimmed = query.trim();
    final rows = trimmed.isEmpty
        ? await selectRows(
            'SELECT track_key, title, artist, updated_at_ms '
            'FROM track_search_cache WHERE updated_at_ms >= ? '
            'ORDER BY updated_at_ms DESC LIMIT ?',
            [Variable<int>(cutoff), Variable<int>(safeLimit)],
          )
        : await selectRows(
            "SELECT track_key, title, artist, updated_at_ms "
            "FROM track_search_cache WHERE updated_at_ms >= ? "
            "AND (title LIKE ? ESCAPE '\\' OR artist LIKE ? ESCAPE '\\') "
            'ORDER BY updated_at_ms DESC LIMIT ?',
            [
              Variable<int>(cutoff),
              Variable<String>('%${_escapeLike(trimmed)}%'),
              Variable<String>('%${_escapeLike(trimmed)}%'),
              Variable<int>(safeLimit),
            ],
          );
    return rows
        .map(
          (r) => DbTrackSearchCacheEntry(
            trackKey: r.read<String>('track_key'),
            title: r.read<String>('title'),
            artist: r.read<String>('artist'),
            updatedAtMs: r.read<int>('updated_at_ms'),
          ),
        )
        .toList();
  }

  /// Resolves cached search titles to full local/canonical tracks that still exist in `tracks`.
  /// Entries older than [ttlMs] are ignored, giving catalog search an offline fallback.
  Future<List<rust.CanonicalTrack>> searchCachedTracks({
    required String query,
    int limit = 20,
    int ttlMs = kTrackSearchCacheTtlMs,
  }) async {
    final safeLimit = limit.clamp(1, 200);
    final cutoff = _now() - (ttlMs < 0 ? 0 : ttlMs);
    final like = '%${_escapeLike(query.trim())}%';
    final rows = await selectRows(
      "SELECT t.* FROM track_search_cache c "
      "JOIN tracks t ON lower(t.title) = lower(c.title) "
      "AND (c.artist = '' OR instr(lower(t.artists_text), lower(c.artist)) > 0) "
      "WHERE c.updated_at_ms >= ? "
      "AND (c.title LIKE ? ESCAPE '\\' OR c.artist LIKE ? ESCAPE '\\') "
      'ORDER BY c.updated_at_ms DESC, t.updated_at_ms DESC LIMIT ?',
      [
        Variable<int>(cutoff),
        Variable<String>(like),
        Variable<String>(like),
        Variable<int>(safeLimit),
      ],
    );
    final tracks = <rust.CanonicalTrack>[];
    final seen = <String>{};
    for (final row in rows) {
      final track = await trackFromRow(row);
      if (seen.add(track.id)) tracks.add(track);
    }
    return tracks;
  }

  /// Deletes search-cache entries older than [ttlMs]; returns how many rows were removed.
  Future<int> pruneTrackSearchCache({
    int ttlMs = kTrackSearchCacheTtlMs,
  }) async {
    final cutoff = _now() - (ttlMs < 0 ? 0 : ttlMs);
    final rows = await selectRows(
      'SELECT COUNT(*) AS c FROM track_search_cache WHERE updated_at_ms < ?',
      [Variable<int>(cutoff)],
    );
    final expired = rows.first.read<int>('c');
    if (expired == 0) return 0;
    await customStatement(
      'DELETE FROM track_search_cache WHERE updated_at_ms < ?',
      [cutoff],
    );
    return expired;
  }

  /// Removes a single cache entry (e.g. after metadata correction or deletion).
  Future<void> deleteTrackSearchCacheEntry(String trackKey) => customStatement(
    'DELETE FROM track_search_cache WHERE track_key = ?',
    [trackKey],
  );

  /// Clears the whole search cache.
  Future<void> clearTrackSearchCache() =>
      customStatement('DELETE FROM track_search_cache');

  // ---- offline queue -----------------------------------------------------------------------
  Future<List<Map<String, Object?>>> pendingOfflineActions({
    int limit = 50,
  }) async {
    final rows = await selectRows(
      "SELECT id, action_type, payload_json, attempts FROM offline_action_queue "
      "WHERE status = 'pending' AND next_attempt_at_ms <= ? ORDER BY id ASC LIMIT ?",
      [Variable<int>(_now()), Variable<int>(limit)],
    );
    return rows
        .map(
          (r) => <String, Object?>{
            'id': r.read<int>('id'),
            'action_type': r.read<String>('action_type'),
            'payload_json': r.read<String>('payload_json'),
            'attempts': r.read<int>('attempts'),
          },
        )
        .toList();
  }

  Future<int> offlineQueueCount() async {
    final rows = await selectRows(
      "SELECT COUNT(*) AS c FROM offline_action_queue WHERE status IN ('pending', 'running')",
    );
    return rows.first.read<int>('c');
  }

  Future<void> markOfflineAction(
    int id, {
    required String status,
    String? error,
    int? retryDelayMs,
  }) => customStatement(
    'UPDATE offline_action_queue SET status = ?, attempts = attempts + 1, last_error = ?, '
    'next_attempt_at_ms = ? WHERE id = ?',
    [status, error, _now() + (retryDelayMs ?? 0), id],
  );

  Future<void> enqueueUniqueOfflineAction(
    String actionType,
    String payloadJson,
  ) async {
    final rows = await selectRows(
      "SELECT 1 FROM offline_action_queue WHERE action_type = ? AND payload_json = ? AND status IN ('pending', 'running') LIMIT 1",
      [Variable<String>(actionType), Variable<String>(payloadJson)],
    );
    if (rows.isNotEmpty) return;
    await customStatement(
      'INSERT INTO offline_action_queue(action_type, payload_json, created_at_ms) VALUES (?,?,?)',
      [actionType, payloadJson, _now()],
    );
  }

  // ---- 0.2.0 podcasts & trackers ------------------------------------------------------------
  Future<void> savePodcastSubscription({
    required String feedUrl,
    required String title,
    String author = '',
    String? artworkUrl,
    String description = '',
  }) => customStatement(
    'INSERT INTO podcast_subscriptions(feed_url, title, author, artwork_url, description, subscribed_at_ms) '
    'VALUES (?,?,?,?,?,?) '
    'ON CONFLICT(feed_url) DO UPDATE SET title=excluded.title, author=excluded.author, '
    'artwork_url=excluded.artwork_url, description=excluded.description',
    [feedUrl, title, author, artworkUrl, description, _now()],
  );

  Future<List<Map<String, Object?>>> podcastSubscriptions() async {
    final rows = await selectRows(
      'SELECT feed_url, title, author, artwork_url, description, subscribed_at_ms, last_checked_at_ms '
      'FROM podcast_subscriptions ORDER BY subscribed_at_ms DESC',
    );
    return rows
        .map(
          (r) => <String, Object?>{
            'feed_url': r.read<String>('feed_url'),
            'title': r.read<String>('title'),
            'author': r.read<String>('author'),
            'artwork_url': r.readNullable<String>('artwork_url'),
            'description': r.read<String>('description'),
            'subscribed_at_ms': r.read<int>('subscribed_at_ms'),
            'last_checked_at_ms': r.readNullable<int>('last_checked_at_ms'),
          },
        )
        .toList();
  }

  Future<void> deletePodcastSubscription(String feedUrl) => customStatement(
    'DELETE FROM podcast_subscriptions WHERE feed_url = ?',
    [feedUrl],
  );

  Future<void> touchPodcastSubscription(String feedUrl) => customStatement(
    'UPDATE podcast_subscriptions SET last_checked_at_ms = ? WHERE feed_url = ?',
    [_now(), feedUrl],
  );

  Future<Map<String, Map<String, Object?>>> podcastEpisodeStates(
    String feedUrl,
  ) async {
    final rows = await selectRows(
      'SELECT episode_id, position_ms, played, downloaded_path, updated_at_ms '
      'FROM podcast_episode_state WHERE feed_url = ?',
      [Variable<String>(feedUrl)],
    );
    return {
      for (final row in rows)
        row.read<String>('episode_id'): <String, Object?>{
          'position_ms': row.read<int>('position_ms'),
          'played': row.read<int>('played') == 1,
          'downloaded_path': row.readNullable<String>('downloaded_path'),
          'updated_at_ms': row.read<int>('updated_at_ms'),
        },
    };
  }

  Future<void> savePodcastEpisodeState({
    required String feedUrl,
    required String episodeId,
    int? positionMs,
    bool? played,
    String? downloadedPath,
  }) async {
    final existing = await selectRows(
      'SELECT position_ms, played, downloaded_path FROM podcast_episode_state '
      'WHERE feed_url = ? AND episode_id = ?',
      [Variable<String>(feedUrl), Variable<String>(episodeId)],
    );
    final oldPosition = existing.isEmpty
        ? 0
        : existing.first.read<int>('position_ms');
    final oldPlayed =
        existing.isNotEmpty && existing.first.read<int>('played') == 1;
    final oldDownloaded = existing.isEmpty
        ? null
        : existing.first.readNullable<String>('downloaded_path');
    await customStatement(
      'INSERT OR REPLACE INTO podcast_episode_state(feed_url, episode_id, position_ms, played, downloaded_path, updated_at_ms) '
      'VALUES (?,?,?,?,?,?)',
      [
        feedUrl,
        episodeId,
        (positionMs ?? oldPosition).clamp(0, 1 << 50),
        (played ?? oldPlayed) ? 1 : 0,
        downloadedPath ?? oldDownloaded,
        _now(),
      ],
    );
  }

  // ---- playlist management (0.3.0) ----------------------------------------------------------
  Future<void> removeTrackFromPlaylist(
    String playlistId,
    String trackId,
  ) async {
    await customStatement(
      'DELETE FROM playlist_tracks WHERE playlist_id = ? AND track_id = ?',
      [playlistId, trackId],
    );
    final remaining = await playlistTrackIds(playlistId);
    await reorderPlaylistTracks(playlistId, remaining);
  }

  Future<void> reorderPlaylistTracks(
    String playlistId,
    List<String> orderedTrackIds,
  ) async {
    await customStatement('DELETE FROM playlist_tracks WHERE playlist_id = ?', [
      playlistId,
    ]);
    await _rewritePlaylistOrder(playlistId, orderedTrackIds);
  }

  Future<void> _rewritePlaylistOrder(
    String playlistId,
    List<String> orderedTrackIds,
  ) async {
    final now = _now();
    var position = 0;
    for (final trackId in orderedTrackIds) {
      await customStatement(
        'INSERT OR IGNORE INTO playlist_tracks(playlist_id, track_id, position, added_at_ms) VALUES (?,?,?,?)',
        [playlistId, trackId, position, now],
      );
      position++;
    }
    await customStatement(
      'UPDATE playlists SET updated_at_ms = ? WHERE id = ?',
      [now, playlistId],
    );
  }
}
