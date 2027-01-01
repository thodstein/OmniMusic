package dev.thodstein.omnimusic.native

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import androidx.media3.common.MediaItem
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID

internal data class TrackRecord(
    val id: String,
    val title: String,
    val artists: List<String>,
    val album: String? = null,
    val durationMs: Long = 0L,
    val isrc: String? = null,
    val isExplicit: Boolean = false,
    val localPath: String? = null,
    val coverUrl: String? = null,
    val sourceHints: Map<String, String> = emptyMap(),
)

internal data class DownloadRecord(
    val id: String,
    val trackId: String?,
    val title: String,
    val artists: List<String>,
    val format: String,
    val status: String,
    val progressBytes: Long,
    val totalBytes: Long,
    val outputPath: String?,
    val error: String?,
    val createdAtMs: Long,
)

internal data class PlaylistRecord(
    val id: String,
    val name: String,
    val description: String?,
    val trackCount: Int,
    val updatedAtMs: Long,
)

internal data class PlaylistTrackRecord(
    val id: String,
    val title: String,
    val artists: List<String>,
    val album: String?,
    val durationMs: Long,
    val localPath: String?,
    val youtubeId: String?,
    val sourceHints: Map<String, String> = emptyMap(),
)

internal data class RadioRecordingRecord(
    val id: String,
    val stationId: String,
    val path: String,
    val startedAtMs: Long,
    val endedAtMs: Long?,
    val sizeBytes: Long,
    val format: String,
)

internal data class NowPlayingRecord(
    val id: Long,
    val title: String,
    val artist: String?,
    val source: String,
    val recognizedAtMs: Long,
    val metadataJson: String,
)

internal data class AlarmRecord(
    val id: String,
    val label: String,
    val hour: Int,
    val minute: Int,
    val daysMask: Int,
    val sourceType: String,
    val sourceRef: String?,
    val fadeSeconds: Int,
    val enabled: Boolean,
    val lastFiredDate: String?,
)

/**
 * SQLite database for the native client, built strictly from the shared SQL migrations.
 *
 * - WAL journal + foreign keys + FTS5 triggers come from the shared migrations.
 * - A backup copy (database + WAL/SHM) is created before any schema upgrade.
 * - Only local derived state lives here; VPN nodes/tokens stay in [SecureSecretStore].
 */
internal class OmniDatabase private constructor(
    context: Context,
) {
    private val appContext = context.applicationContext
    private val helper = Helper(appContext)

    private class Helper(
        context: Context,
    ) : SQLiteOpenHelper(
            context,
            DATABASE_NAME,
            null,
            latestVersion(context),
        ) {
        private val helperContext: Context = context.applicationContext

        init {
            setWriteAheadLoggingEnabled(true)
        }

        override fun onConfigure(db: SQLiteDatabase) {
            super.onConfigure(db)
            db.setForeignKeyConstraintsEnabled(true)
        }

        override fun onCreate(db: SQLiteDatabase) {
            applyMigrations(db, 0, latestVersion(helperContext))
        }

        override fun onUpgrade(
            db: SQLiteDatabase,
            oldVersion: Int,
            newVersion: Int,
        ) {
            applyMigrations(db, oldVersion, newVersion)
        }
    }

    fun close() {
        synchronized(lock) { helper.close() }
    }

    fun getSetting(key: String): String? =
        synchronized(lock) {
            helper.readableDatabase
                .rawQuery("SELECT value_json FROM settings WHERE key = ? LIMIT 1", arrayOf(key))
                .use { cursor ->
                    if (cursor.moveToFirst()) cursor.getString(0) else null
                }
        }

    fun putSetting(
        key: String,
        value: String,
    ) {
        synchronized(lock) {
            val values =
                ContentValues().apply {
                    put("key", key)
                    put("value_json", value)
                    put("updated_at_ms", System.currentTimeMillis())
                }
            helper.writableDatabase.insertWithOnConflict("settings", null, values, SQLiteDatabase.CONFLICT_REPLACE)
        }
    }

    fun deleteSetting(key: String) {
        synchronized(lock) {
            helper.writableDatabase.delete("settings", "key = ?", arrayOf(key))
        }
    }

    /** Records a playback transition in `play_history` (tracks) or `radio_history` (radio). */
    fun recordPlayback(item: MediaItem) {
        val mediaId = item.mediaId
        if (mediaId.isBlank() || mediaId == MediaIds.ROOT) return
        val now = System.currentTimeMillis()
        val meta = item.mediaMetadata
        val title =
            meta.title
                ?.toString()
                ?.trim()
                .orEmpty()
                .ifEmpty { mediaId }
        val artist =
            meta.artist
                ?.toString()
                ?.trim()
                .orEmpty()
        val durationMs = (meta.durationMs ?: 0L).coerceAtLeast(0L)
        synchronized(lock) {
            val db = helper.writableDatabase
            val stationId = MediaIds.radioStationId(mediaId)
            if (stationId != null) {
                val values =
                    ContentValues().apply {
                        put("station_id", stationId)
                        put("started_at_ms", now)
                    }
                db.insertWithOnConflict("radio_history", null, values, SQLiteDatabase.CONFLICT_REPLACE)
                return
            }
            val artists = ArrayList<String>()
            if (artist.isNotBlank()) {
                artist
                    .split(",")
                    .map { it.trim() }
                    .filter { it.isNotEmpty() }
                    .forEach { artists.add(it) }
            }
            val trackValues =
                ContentValues().apply {
                    put("id", mediaId)
                    put("title", title)
                    put("artists_json", JSONArray(artists).toString())
                    put("artists_text", artists.joinToString(", "))
                    put("duration_ms", durationMs)
                    put("added_at_ms", now)
                    put("updated_at_ms", now)
                }
            db.insertWithOnConflict("tracks", null, trackValues, SQLiteDatabase.CONFLICT_IGNORE)
            val contextLabel =
                when {
                    MediaIds.localTrackId(mediaId) != null -> "library"
                    MediaIds.ytmVideoId(mediaId) != null -> "ytm"
                    else -> "native"
                }
            val history =
                ContentValues().apply {
                    put("track_id", mediaId)
                    put("started_at_ms", now)
                    put("ms_played", 0)
                    put("completed", 0)
                    put("skipped_early", 0)
                    put("context", contextLabel)
                }
            db.insert("play_history", null, history)
        }
    }

    /** Saves the last known radio ICY metadata in `now_playing_log`. */
    fun recordNowPlaying(
        title: String,
        artist: String?,
        metadataJson: String,
    ) {
        if (title.isBlank()) return
        synchronized(lock) {
            val values =
                ContentValues().apply {
                    put("title", title.take(300))
                    put("artist", artist?.take(300))
                    put("source", "radio")
                    put("recognized_at_ms", System.currentTimeMillis())
                    put("metadata_json", metadataJson.take(4096))
                }
            helper.writableDatabase.insert("now_playing_log", null, values)
        }
    }

    fun playHistoryCount(): Int =
        synchronized(lock) {
            helper.readableDatabase
                .rawQuery("SELECT COUNT(*) FROM play_history", null)
                .use { cursor -> if (cursor.moveToFirst()) cursor.getInt(0) else 0 }
        }

    fun latestPlayHistory(limit: Int): List<JSONObject> =
        synchronized(lock) {
            val out = ArrayList<JSONObject>()
            helper.readableDatabase
                .rawQuery(
                    """
                    SELECT h.id, h.track_id, h.started_at_ms, h.context,
                           COALESCE(t.title, h.track_id) AS title,
                           COALESCE(t.artists_text, '') AS artists
                    FROM play_history h
                    LEFT JOIN tracks t ON t.id = h.track_id
                    ORDER BY h.started_at_ms DESC
                    LIMIT ?
                    """.trimIndent(),
                    arrayOf(limit.coerceAtLeast(1).toString()),
                ).use { cursor ->
                    while (cursor.moveToNext()) {
                        out.add(
                            JSONObject().apply {
                                put("id", cursor.getLong(0))
                                put("trackId", cursor.getString(1) ?: "")
                                put("startedAtMs", cursor.getLong(2))
                                put("context", cursor.getString(3) ?: "")
                                put("title", cursor.getString(4) ?: "")
                                put("artists", cursor.getString(5) ?: "")
                            },
                        )
                    }
                }
            out
        }

    // ---- Canonical tracks / favorites --------------------------------------------------------

    private fun ensureTrackLocked(
        db: SQLiteDatabase,
        track: TrackRecord,
    ) {
        val now = System.currentTimeMillis()
        val artistsJson = JSONArray(track.artists).toString()
        val safeLocalPath = track.localPath?.takeIf { it.isNotBlank() && !it.startsWith("http", ignoreCase = true) }
        val values =
            ContentValues().apply {
                put("id", track.id)
                put("title", track.title.ifBlank { track.id })
                put("artists_json", artistsJson)
                put("artists_text", track.artists.joinToString(", "))
                put("album", track.album)
                put("duration_ms", track.durationMs.coerceAtLeast(0L))
                put("isrc", track.isrc)
                put("is_explicit", if (track.isExplicit) 1 else 0)
                put("cover_url", track.coverUrl)
                put("local_path", safeLocalPath)
                put("added_at_ms", now)
                put("updated_at_ms", now)
            }
        db.insertWithOnConflict("tracks", null, values, SQLiteDatabase.CONFLICT_IGNORE)
        for ((sourceId, remoteId) in track.sourceHints) {
            if (sourceId.isBlank() || remoteId.isBlank() || remoteId.contains("://")) continue
            val hint =
                ContentValues().apply {
                    put("track_id", track.id)
                    put("source_id", sourceId)
                    put("remote_id", remoteId)
                }
            db.insertWithOnConflict("track_sources", null, hint, SQLiteDatabase.CONFLICT_IGNORE)
        }
    }

    fun setFavorite(
        track: TrackRecord,
        favorite: Boolean,
    ) {
        if (track.id.isBlank()) return
        synchronized(lock) {
            val db = helper.writableDatabase
            if (favorite) {
                ensureTrackLocked(db, track)
                val values =
                    ContentValues().apply {
                        put("track_id", track.id)
                        put("created_at_ms", System.currentTimeMillis())
                    }
                db.insertWithOnConflict("favorites", null, values, SQLiteDatabase.CONFLICT_IGNORE)
            } else {
                db.delete("favorites", "track_id = ?", arrayOf(track.id))
            }
        }
    }

    fun canonicalFavoriteIds(): List<String> =
        synchronized(lock) {
            val out = ArrayList<String>()
            helper.readableDatabase
                .rawQuery("SELECT track_id FROM favorites ORDER BY created_at_ms DESC", null)
                .use { cursor ->
                    while (cursor.moveToNext()) {
                        cursor.getString(0)?.takeIf { it.isNotBlank() }?.let { out.add(it) }
                    }
                }
            out
        }

    // ---- Radio stations (canonical table) ----------------------------------------------------

    fun upsertRadioStations(stations: List<RadioStation>) {
        if (stations.isEmpty()) return
        synchronized(lock) {
            val db = helper.writableDatabase
            val now = System.currentTimeMillis()
            for (station in stations) {
                if (station.id.isBlank() ||
                    !(station.streamUrl.startsWith("http://") || station.streamUrl.startsWith("https://"))
                ) {
                    continue
                }
                val route =
                    when (station.regionRoute) {
                        "DirectRF", "ProxyEU", "Auto" -> station.regionRoute
                        else -> "Auto"
                    }
                val existingFavorite =
                    db
                        .rawQuery(
                            "SELECT is_favorite FROM radio_stations WHERE id = ? LIMIT 1",
                            arrayOf(station.id),
                        ).use { c ->
                            if (c.moveToFirst()) c.getInt(0) else null
                        }
                val values =
                    ContentValues().apply {
                        put("id", station.id)
                        put("name", station.name.ifBlank { station.id })
                        put("stream_url", station.streamUrl)
                        put("homepage", station.homepage)
                        put("favicon_url", station.faviconUrl)
                        put("country_code", station.countryCode)
                        put("tags_json", JSONArray(station.tags).toString())
                        put("codec", station.codec)
                        put("bitrate_kbps", station.bitrateKbps.coerceAtLeast(0))
                        put("region_route", route)
                        put("is_custom", if (station.isCustom) 1 else 0)
                        put("is_favorite", existingFavorite ?: 0)
                        put("created_at_ms", now)
                        put("updated_at_ms", now)
                    }
                if (existingFavorite == null) {
                    db.insertWithOnConflict("radio_stations", null, values, SQLiteDatabase.CONFLICT_IGNORE)
                } else {
                    // Preserve created_at_ms and is_favorite on catalog refresh.
                    db.update("radio_stations", values, "id = ?", arrayOf(station.id))
                }
            }
        }
    }

    fun setRadioFavorite(
        stationId: String,
        favorite: Boolean,
    ) {
        if (stationId.isBlank()) return
        synchronized(lock) {
            val db = helper.writableDatabase
            val values =
                ContentValues().apply {
                    put("is_favorite", if (favorite) 1 else 0)
                    put("updated_at_ms", System.currentTimeMillis())
                }
            db.update("radio_stations", values, "id = ?", arrayOf(stationId))
        }
    }

    fun favoriteRadioIds(): List<String> =
        synchronized(lock) {
            val out = ArrayList<String>()
            helper.readableDatabase
                .rawQuery("SELECT id FROM radio_stations WHERE is_favorite = 1 ORDER BY name", null)
                .use { cursor ->
                    while (cursor.moveToNext()) {
                        cursor.getString(0)?.let { out.add(it) }
                    }
                }
            out
        }

    // ---- Downloads ---------------------------------------------------------------------------

    fun insertDownload(
        trackId: String?,
        title: String,
        artists: List<String>,
        format: String = "auto",
        quality: String = "auto",
    ): String {
        val id = UUID.randomUUID().toString()
        val now = System.currentTimeMillis()
        synchronized(lock) {
            val values =
                ContentValues().apply {
                    put("id", id)
                    put("track_id", trackId)
                    put("title", title.take(500))
                    put("artists_json", JSONArray(artists).toString())
                    putNull("source_id")
                    put("quality", quality)
                    put("format", format)
                    put("status", "pending")
                    put("progress_bytes", 0L)
                    put("total_bytes", 0L)
                    put("created_at_ms", now)
                    put("updated_at_ms", now)
                }
            helper.writableDatabase.insertOrThrow("downloads", null, values)
        }
        return id
    }

    fun updateDownload(
        id: String,
        status: String? = null,
        progressBytes: Long? = null,
        totalBytes: Long? = null,
        outputPath: String? = null,
        error: String? = null,
    ) {
        synchronized(lock) {
            val values =
                ContentValues().apply {
                    status?.let { put("status", it) }
                    progressBytes?.let { put("progress_bytes", it.coerceAtLeast(0L)) }
                    totalBytes?.let { put("total_bytes", it.coerceAtLeast(0L)) }
                    outputPath?.let { put("output_path", it) }
                    put("error", error)
                    put("updated_at_ms", System.currentTimeMillis())
                }
            helper.writableDatabase.update("downloads", values, "id = ?", arrayOf(id))
        }
    }

    fun deleteDownload(id: String) {
        synchronized(lock) {
            helper.writableDatabase.delete("downloads", "id = ?", arrayOf(id))
        }
    }

    fun listDownloads(limit: Int = 100): List<DownloadRecord> =
        synchronized(lock) {
            val out = ArrayList<DownloadRecord>()
            helper.readableDatabase
                .rawQuery(
                    "SELECT id, track_id, title, artists_json, format, status, progress_bytes, total_bytes, " +
                        "output_path, error, created_at_ms FROM downloads ORDER BY created_at_ms DESC LIMIT ?",
                    arrayOf(limit.coerceAtLeast(1).toString()),
                ).use { c ->
                    while (c.moveToNext()) {
                        val artists = ArrayList<String>()
                        runCatching {
                            val array = JSONArray(c.getString(3) ?: "[]")
                            for (i in 0 until array.length()) {
                                array.optString(i).takeIf { it.isNotBlank() }?.let { artists.add(it) }
                            }
                        }
                        out.add(
                            DownloadRecord(
                                id = c.getString(0),
                                trackId = if (c.isNull(1)) null else c.getString(1),
                                title = c.getString(2) ?: "",
                                artists = artists,
                                format = c.getString(4) ?: "auto",
                                status = c.getString(5) ?: "pending",
                                progressBytes = c.getLong(6),
                                totalBytes = c.getLong(7),
                                outputPath = if (c.isNull(8)) null else c.getString(8),
                                error = if (c.isNull(9)) null else c.getString(9),
                                createdAtMs = c.getLong(10),
                            ),
                        )
                    }
                }
            out
        }

    // ---- Playlists / import ------------------------------------------------------------------

    fun createPlaylist(
        name: String,
        description: String? = null,
    ): String {
        val id = UUID.randomUUID().toString()
        val now = System.currentTimeMillis()
        synchronized(lock) {
            val values =
                ContentValues().apply {
                    put("id", id)
                    put("name", name.take(300))
                    put("description", description)
                    put("is_smart", 0)
                    put("created_at_ms", now)
                    put("updated_at_ms", now)
                }
            helper.writableDatabase.insertOrThrow("playlists", null, values)
        }
        return id
    }

    /**
     * Returns the id of the oldest non-smart local playlist named [name], or `null` when no
     * playlist matches. Used to reuse an existing playlist instead of importing a duplicate.
     */
    fun findPlaylistByName(name: String): String? {
        val normalized = normalizePlaylistName(name)
        if (normalized.isEmpty()) return null
        return synchronized(lock) {
            helper.readableDatabase
                .rawQuery(
                    "SELECT id FROM playlists WHERE is_smart = 0 AND name = ? " +
                        "ORDER BY created_at_ms ASC, id ASC LIMIT 1",
                    arrayOf(normalized),
                ).use { c -> if (c.moveToFirst()) c.getString(0)?.takeIf { it.isNotBlank() } else null }
        }
    }

    /**
     * Returns the existing local track id linked to [sourceId]/[remoteId] in `track_sources`, or
     * `null` when no track matches. URL-like remote ids are rejected.
     */
    fun findTrackIdBySourceRemoteId(
        sourceId: String,
        remoteId: String,
    ): String? {
        val source = sourceId.trim()
        val remote = remoteId.trim()
        if (source.isEmpty() || remote.isEmpty() || remote.contains("://")) return null
        return synchronized(lock) {
            helper.readableDatabase
                .rawQuery(
                    "SELECT track_id FROM track_sources WHERE source_id = ? AND remote_id = ? " +
                        "ORDER BY track_id ASC LIMIT 1",
                    arrayOf(source, remote),
                ).use { c -> if (c.moveToFirst()) c.getString(0)?.takeIf { it.isNotBlank() } else null }
        }
    }

    fun deletePlaylist(id: String) {
        synchronized(lock) {
            // playlist_tracks cascades via foreign keys.
            helper.writableDatabase.delete("playlists", "id = ?", arrayOf(id))
        }
    }

    fun listPlaylists(): List<PlaylistRecord> =
        synchronized(lock) {
            val out = ArrayList<PlaylistRecord>()
            helper.readableDatabase
                .rawQuery(
                    "SELECT p.id, p.name, p.description, p.updated_at_ms, " +
                        "(SELECT COUNT(*) FROM playlist_tracks pt WHERE pt.playlist_id = p.id) AS cnt " +
                        "FROM playlists p WHERE p.is_smart = 0 ORDER BY p.updated_at_ms DESC",
                    null,
                ).use { c ->
                    while (c.moveToNext()) {
                        out.add(
                            PlaylistRecord(
                                id = c.getString(0),
                                name = c.getString(1) ?: "",
                                description = if (c.isNull(2)) null else c.getString(2),
                                updatedAtMs = c.getLong(3),
                                trackCount = c.getInt(4),
                            ),
                        )
                    }
                }
            out
        }

    fun addTrackToPlaylist(
        playlistId: String,
        track: TrackRecord,
    ): Boolean {
        if (playlistId.isBlank() || track.id.isBlank()) return false
        synchronized(lock) {
            val db = helper.writableDatabase
            ensureTrackLocked(db, track)
            val exists =
                db
                    .rawQuery(
                        "SELECT 1 FROM playlist_tracks WHERE playlist_id = ? AND track_id = ? LIMIT 1",
                        arrayOf(playlistId, track.id),
                    ).use { c -> c.moveToFirst() }
            if (exists) return false
            val nextPosition =
                db
                    .rawQuery(
                        "SELECT COALESCE(MAX(position) + 1, 0) FROM playlist_tracks WHERE playlist_id = ?",
                        arrayOf(playlistId),
                    ).use { c -> if (c.moveToFirst()) c.getLong(0) else 0L }
            val now = System.currentTimeMillis()
            val values =
                ContentValues().apply {
                    put("playlist_id", playlistId)
                    put("track_id", track.id)
                    put("position", nextPosition)
                    put("added_at_ms", now)
                }
            val inserted = db.insertWithOnConflict("playlist_tracks", null, values, SQLiteDatabase.CONFLICT_IGNORE)
            if (inserted != -1L) {
                val update = ContentValues().apply { put("updated_at_ms", now) }
                db.update("playlists", update, "id = ?", arrayOf(playlistId))
                return true
            }
            return false
        }
    }

    fun playlistTracks(playlistId: String): List<PlaylistTrackRecord> =
        synchronized(lock) {
            val out = ArrayList<PlaylistTrackRecord>()
            val hintsByTrack = HashMap<String, MutableMap<String, String>>()
            helper.readableDatabase
                .rawQuery(
                    "SELECT ts.track_id, ts.source_id, ts.remote_id FROM track_sources ts " +
                        "JOIN playlist_tracks pt ON pt.track_id = ts.track_id " +
                        "WHERE pt.playlist_id = ?",
                    arrayOf(playlistId),
                ).use { hc ->
                    while (hc.moveToNext()) {
                        val trackId = hc.getString(0)?.trim().orEmpty()
                        val sourceId = hc.getString(1)?.trim().orEmpty()
                        val remoteId = hc.getString(2)?.trim().orEmpty()
                        if (trackId.isEmpty() || sourceId.isEmpty() || remoteId.isEmpty()) continue
                        if (remoteId.contains("://")) continue
                        hintsByTrack.getOrPut(trackId) { LinkedHashMap() }[sourceId] = remoteId
                    }
                }
            helper.readableDatabase
                .rawQuery(
                    "SELECT t.id, t.title, t.artists_json, t.album, t.duration_ms, t.local_path, " +
                        "(SELECT ts.remote_id FROM track_sources ts WHERE ts.track_id = t.id " +
                        "AND ts.source_id = 'youtube' LIMIT 1) AS youtube_id " +
                        "FROM playlist_tracks pt JOIN tracks t ON t.id = pt.track_id " +
                        "WHERE pt.playlist_id = ? ORDER BY pt.position ASC",
                    arrayOf(playlistId),
                ).use { c ->
                    while (c.moveToNext()) {
                        val trackId = c.getString(0)
                        val artists = ArrayList<String>()
                        runCatching {
                            val array = JSONArray(c.getString(2) ?: "[]")
                            for (i in 0 until array.length()) {
                                array.optString(i).takeIf { it.isNotBlank() }?.let { artists.add(it) }
                            }
                        }
                        out.add(
                            PlaylistTrackRecord(
                                id = trackId,
                                title = c.getString(1) ?: "",
                                artists = artists,
                                album = if (c.isNull(3)) null else c.getString(3),
                                durationMs = c.getLong(4),
                                localPath = if (c.isNull(5)) null else c.getString(5),
                                youtubeId = if (c.isNull(6)) null else c.getString(6),
                                sourceHints = hintsByTrack[trackId].orEmpty(),
                            ),
                        )
                    }
                }
            out
        }

    fun saveImportJob(
        source: String,
        input: String,
        status: String,
        total: Int,
        matched: Int,
        reportJson: String,
    ): String {
        val id = UUID.randomUUID().toString()
        val now = System.currentTimeMillis()
        synchronized(lock) {
            val values =
                ContentValues().apply {
                    put("id", id)
                    put("source", source)
                    put("input", input.take(4096))
                    put("status", status)
                    put("total_items", total)
                    put("matched_items", matched)
                    put("report_json", reportJson)
                    put("created_at_ms", now)
                    put("updated_at_ms", now)
                }
            helper.writableDatabase.insertWithOnConflict("import_jobs", null, values, SQLiteDatabase.CONFLICT_IGNORE)
        }
        return id
    }

    // ---- Radio recordings / now playing log / alarms -----------------------------------------

    fun addRadioRecording(
        stationId: String,
        path: String,
        startedAtMs: Long,
        endedAtMs: Long?,
        sizeBytes: Long,
        format: String = "stream",
    ) {
        synchronized(lock) {
            val values =
                ContentValues().apply {
                    put("id", UUID.randomUUID().toString())
                    put("station_id", stationId)
                    put("path", path)
                    put("started_at_ms", startedAtMs)
                    put("ended_at_ms", endedAtMs)
                    put("size_bytes", sizeBytes.coerceAtLeast(0L))
                    put("format", format)
                }
            helper.writableDatabase.insertWithOnConflict(
                "radio_recordings",
                null,
                values,
                SQLiteDatabase.CONFLICT_IGNORE,
            )
        }
    }

    fun listRadioRecordings(limit: Int = 50): List<RadioRecordingRecord> =
        synchronized(lock) {
            val out = ArrayList<RadioRecordingRecord>()
            helper.readableDatabase
                .rawQuery(
                    "SELECT id, station_id, path, started_at_ms, ended_at_ms, size_bytes, format " +
                        "FROM radio_recordings ORDER BY started_at_ms DESC LIMIT ?",
                    arrayOf(limit.coerceAtLeast(1).toString()),
                ).use { c ->
                    while (c.moveToNext()) {
                        out.add(
                            RadioRecordingRecord(
                                id = c.getString(0),
                                stationId = c.getString(1),
                                path = c.getString(2),
                                startedAtMs = c.getLong(3),
                                endedAtMs = if (c.isNull(4)) null else c.getLong(4),
                                sizeBytes = c.getLong(5),
                                format = c.getString(6),
                            ),
                        )
                    }
                }
            out
        }

    fun latestNowPlaying(limit: Int = 50): List<NowPlayingRecord> =
        synchronized(lock) {
            val out = ArrayList<NowPlayingRecord>()
            helper.readableDatabase
                .rawQuery(
                    "SELECT id, title, artist, source, recognized_at_ms, metadata_json " +
                        "FROM now_playing_log ORDER BY recognized_at_ms DESC LIMIT ?",
                    arrayOf(limit.coerceAtLeast(1).toString()),
                ).use { c ->
                    while (c.moveToNext()) {
                        out.add(
                            NowPlayingRecord(
                                id = c.getLong(0),
                                title = c.getString(1) ?: "",
                                artist = if (c.isNull(2)) null else c.getString(2),
                                source = c.getString(3) ?: "radio",
                                recognizedAtMs = c.getLong(4),
                                metadataJson = c.getString(5) ?: "{}",
                            ),
                        )
                    }
                }
            out
        }

    fun listAlarms(): List<AlarmRecord> =
        synchronized(lock) {
            val out = ArrayList<AlarmRecord>()
            helper.readableDatabase
                .rawQuery(
                    "SELECT id, label, hour, minute, days_mask, source_type, source_ref, fade_seconds, " +
                        "enabled, last_fired_date FROM alarms ORDER BY hour, minute",
                    null,
                ).use { c ->
                    while (c.moveToNext()) {
                        out.add(
                            AlarmRecord(
                                id = c.getString(0),
                                label = c.getString(1) ?: "",
                                hour = c.getInt(2),
                                minute = c.getInt(3),
                                daysMask = c.getInt(4),
                                sourceType = c.getString(5) ?: "wave",
                                sourceRef = if (c.isNull(6)) null else c.getString(6),
                                fadeSeconds = c.getInt(7),
                                enabled = c.getInt(8) == 1,
                                lastFiredDate = if (c.isNull(9)) null else c.getString(9),
                            ),
                        )
                    }
                }
            out
        }

    fun upsertAlarm(alarm: AlarmRecord) {
        synchronized(lock) {
            val sourceType =
                when (alarm.sourceType) {
                    "wave", "playlist", "track", "radio" -> alarm.sourceType
                    else -> "wave"
                }
            val values =
                ContentValues().apply {
                    put("id", alarm.id)
                    put("label", alarm.label.take(200))
                    put("hour", alarm.hour.coerceIn(0, 23))
                    put("minute", alarm.minute.coerceIn(0, 59))
                    put("days_mask", alarm.daysMask and 0x7F)
                    put("source_type", sourceType)
                    put("source_ref", alarm.sourceRef)
                    put("fade_seconds", alarm.fadeSeconds.coerceAtLeast(0))
                    put("enabled", if (alarm.enabled) 1 else 0)
                    put("last_fired_date", alarm.lastFiredDate)
                }
            helper.writableDatabase.insertWithOnConflict("alarms", null, values, SQLiteDatabase.CONFLICT_REPLACE)
        }
    }

    fun deleteAlarm(id: String) {
        synchronized(lock) {
            helper.writableDatabase.delete("alarms", "id = ?", arrayOf(id))
        }
    }

    fun markAlarmFired(
        id: String,
        date: String,
    ) {
        synchronized(lock) {
            val values = ContentValues().apply { put("last_fired_date", date) }
            helper.writableDatabase.update("alarms", values, "id = ?", arrayOf(id))
        }
    }

    // ---- Sync documents ----------------------------------------------------------------------

    /** Builds local LWW documents from canonical favorites and non-secret settings. */
    fun localSyncDocumentsJson(nowMs: Long = System.currentTimeMillis()): String {
        val docs = ArrayList<SyncDocumentData>()
        synchronized(lock) {
            val db = helper.readableDatabase
            db
                .rawQuery(
                    "SELECT f.track_id, t.title, t.artists_text, t.album, t.duration_ms, t.updated_at_ms " +
                        "FROM favorites f JOIN tracks t ON t.id = f.track_id ORDER BY f.created_at_ms DESC",
                    null,
                ).use { c ->
                    while (c.moveToNext()) {
                        val trackId = c.getString(0) ?: continue
                        val payload =
                            JSONObject().apply {
                                put("mediaId", trackId)
                                put("title", c.getString(1) ?: "")
                                put("artist", c.getString(2) ?: "")
                                if (!c.isNull(3)) put("album", c.getString(3))
                                put("durationMs", c.getLong(4))
                                put("updatedAtMs", c.getLong(5))
                            }
                        docs.add(
                            SyncDocumentData(
                                "favorites",
                                trackId,
                                payload.toString(),
                                c.getLong(5).coerceAtLeast(1L),
                                false,
                            ),
                        )
                    }
                }
            db
                .rawQuery(
                    "SELECT key, value_json, updated_at_ms FROM settings " +
                        "WHERE key NOT IN ('favorites_v1', 'recent_v1', 'disliked_v1') ORDER BY key",
                    null,
                ).use { c ->
                    while (c.moveToNext()) {
                        val key = c.getString(0) ?: continue
                        if (key.startsWith("secret", ignoreCase = true)) continue
                        docs.add(
                            SyncDocumentData(
                                "settings",
                                key,
                                c.getString(1) ?: "",
                                c.getLong(2).coerceAtLeast(1L),
                                false,
                            ),
                        )
                    }
                }
        }
        return buildSyncDocumentsJson(docs)
    }

    fun readSyncDocumentsJson(): String {
        val docs = ArrayList<SyncDocumentData>()
        synchronized(lock) {
            helper.readableDatabase
                .rawQuery(
                    "SELECT collection, entity_id, payload_json, updated_at_ms, deleted FROM sync_documents",
                    null,
                ).use { c ->
                    while (c.moveToNext()) {
                        docs.add(
                            SyncDocumentData(
                                collection = c.getString(0) ?: "",
                                entityId = c.getString(1) ?: "",
                                payloadJson = c.getString(2) ?: "",
                                updatedAtMs = c.getLong(3),
                                deleted = c.getInt(4) == 1,
                            ),
                        )
                    }
                }
        }
        return buildSyncDocumentsJson(docs)
    }

    /**
     * Persists merged sync documents and applies the LWW winners to canonical tables
     * (favorites and settings). Payloads never contain secrets.
     */
    fun applySyncDocuments(docsJson: String) {
        val docs = parseSyncDocuments(docsJson)
        if (docs.isEmpty()) return
        synchronized(lock) {
            val db = helper.writableDatabase
            for (doc in docs) {
                val values =
                    ContentValues().apply {
                        put("collection", doc.collection)
                        put("entity_id", doc.entityId)
                        put("payload_json", doc.payloadJson)
                        put("updated_at_ms", doc.updatedAtMs)
                        put("deleted", if (doc.deleted) 1 else 0)
                    }
                db.insertWithOnConflict("sync_documents", null, values, SQLiteDatabase.CONFLICT_REPLACE)
                when (doc.collection) {
                    "settings" -> {
                        if (!doc.deleted) putSetting(doc.entityId, doc.payloadJson)
                    }
                    "favorites" -> {
                        if (doc.deleted) {
                            db.delete("favorites", "track_id = ?", arrayOf(doc.entityId))
                        } else {
                            runCatching {
                                val payload = JSONObject(doc.payloadJson)
                                val mediaId =
                                    payload.optString("mediaId").takeIf { it.isNotBlank() } ?: doc.entityId
                                val artists =
                                    payload
                                        .optString("artist")
                                        .split(",")
                                        .map { it.trim() }
                                        .filter { it.isNotEmpty() }
                                ensureTrackLocked(
                                    db,
                                    TrackRecord(
                                        id = mediaId,
                                        title = payload.optString("title").ifBlank { mediaId },
                                        artists = artists,
                                        album = payload.optString("album").takeIf { it.isNotBlank() && it != "null" },
                                        durationMs = payload.optLong("durationMs", 0L),
                                        sourceHints =
                                            if (MediaIds.ytmVideoId(mediaId) != null) {
                                                mapOf("youtube" to MediaIds.ytmVideoId(mediaId)!!)
                                            } else {
                                                emptyMap()
                                            },
                                    ),
                                )
                                val fav =
                                    ContentValues().apply {
                                        put("track_id", mediaId)
                                        put("created_at_ms", doc.updatedAtMs)
                                    }
                                db.insertWithOnConflict("favorites", null, fav, SQLiteDatabase.CONFLICT_IGNORE)
                            }
                        }
                    }
                }
            }
            // Keep legacy favorites JSON in sync with canonical favorites for LibraryStore.
            refreshLegacyFavoritesLocked(db)
        }
    }

    private fun refreshLegacyFavoritesLocked(db: SQLiteDatabase) {
        val array = JSONArray()
        db
            .rawQuery(
                "SELECT f.track_id, t.title, t.artists_text, t.album, t.duration_ms " +
                    "FROM favorites f JOIN tracks t ON t.id = f.track_id ORDER BY f.created_at_ms DESC",
                null,
            ).use { c ->
                while (c.moveToNext()) {
                    val obj =
                        JSONObject().apply {
                            put("mediaId", c.getString(0) ?: "")
                            put("title", c.getString(1) ?: "")
                            val artist = c.getString(2) ?: ""
                            if (artist.isNotBlank()) put("artist", artist)
                            if (!c.isNull(3) && !c.getString(3).isNullOrBlank()) put("album", c.getString(3))
                            val duration = c.getLong(4)
                            if (duration > 0L) put("durationMs", duration)
                        }
                    array.put(obj)
                }
            }
        val values =
            ContentValues().apply {
                put("key", "favorites_v1")
                put("value_json", array.toString())
                put("updated_at_ms", System.currentTimeMillis())
            }
        db.insertWithOnConflict("settings", null, values, SQLiteDatabase.CONFLICT_REPLACE)
    }

    fun saveChordCache(sheet: ChordSheetData) {
        if (sheet.title.isBlank() && sheet.content.isBlank()) return
        val key = "${sheet.artist.trim().lowercase()}::${sheet.title.trim().lowercase()}"
        synchronized(lock) {
            val values =
                ContentValues().apply {
                    put("track_key", key)
                    put("title", sheet.title)
                    put("artist", sheet.artist)
                    put("original_key", sheet.originalKey)
                    put("content", sheet.content)
                    put("format", sheet.format)
                    put("source", sheet.source)
                    put("updated_at_ms", System.currentTimeMillis())
                }
            helper.writableDatabase.insertWithOnConflict("chords_cache", null, values, SQLiteDatabase.CONFLICT_REPLACE)
        }
    }

    fun savePodcastSubscription(
        feedUrl: String,
        title: String,
        author: String,
        artworkUrl: String?,
        description: String,
    ) {
        synchronized(lock) {
            val values =
                ContentValues().apply {
                    put("feed_url", feedUrl)
                    put("title", title)
                    put("author", author)
                    put("artwork_url", artworkUrl)
                    put("description", description)
                    put("subscribed_at_ms", System.currentTimeMillis())
                }
            helper.writableDatabase.insertWithOnConflict(
                "podcast_subscriptions",
                null,
                values,
                SQLiteDatabase.CONFLICT_REPLACE,
            )
        }
    }

    fun listPodcastSubscriptions(): List<JSONObject> =
        synchronized(lock) {
            val out = ArrayList<JSONObject>()
            helper.readableDatabase
                .rawQuery(
                    "SELECT feed_url, title, author, artwork_url, description, subscribed_at_ms " +
                        "FROM podcast_subscriptions ORDER BY subscribed_at_ms DESC",
                    null,
                ).use { cursor ->
                    while (cursor.moveToNext()) {
                        out.add(
                            JSONObject().apply {
                                put("feed_url", cursor.getString(0))
                                put("title", cursor.getString(1))
                                put("author", cursor.getString(2) ?: "")
                                put("artwork_url", if (cursor.isNull(3)) null else cursor.getString(3))
                                put("description", cursor.getString(4) ?: "")
                                put("subscribed_at_ms", cursor.getLong(5))
                            },
                        )
                    }
                }
            out
        }

    fun deletePodcastSubscription(feedUrl: String) {
        synchronized(lock) {
            helper.writableDatabase.delete("podcast_subscriptions", "feed_url = ?", arrayOf(feedUrl))
        }
    }

    fun podcastEpisodeStates(feedUrl: String): Map<String, JSONObject> =
        synchronized(lock) {
            val out = LinkedHashMap<String, JSONObject>()
            helper.readableDatabase
                .rawQuery(
                    "SELECT episode_id, position_ms, played, downloaded_path FROM podcast_episode_state " +
                        "WHERE feed_url = ?",
                    arrayOf(feedUrl),
                ).use { cursor ->
                    while (cursor.moveToNext()) {
                        val id = cursor.getString(0)
                        out[id] =
                            JSONObject().apply {
                                put("episode_id", id)
                                put("position_ms", cursor.getLong(1))
                                put("played", cursor.getInt(2) == 1)
                                put("downloaded_path", if (cursor.isNull(3)) null else cursor.getString(3))
                            }
                    }
                }
            out
        }

    fun savePodcastEpisodeState(
        feedUrl: String,
        episodeId: String,
        positionMs: Long? = null,
        played: Boolean? = null,
        downloadedPath: String? = null,
    ) {
        synchronized(lock) {
            var oldPosition = 0L
            var oldPlayed = false
            var oldDownloaded: String? = null
            helper.readableDatabase
                .rawQuery(
                    "SELECT position_ms, played, downloaded_path FROM podcast_episode_state " +
                        "WHERE feed_url = ? AND episode_id = ?",
                    arrayOf(feedUrl, episodeId),
                ).use { cursor ->
                    if (cursor.moveToFirst()) {
                        oldPosition = cursor.getLong(0)
                        oldPlayed = cursor.getInt(1) == 1
                        oldDownloaded = if (cursor.isNull(2)) null else cursor.getString(2)
                    }
                }
            val values =
                ContentValues().apply {
                    put("feed_url", feedUrl)
                    put("episode_id", episodeId)
                    put("position_ms", (positionMs ?: oldPosition).coerceAtLeast(0L))
                    put("played", if (played ?: oldPlayed) 1 else 0)
                    put("downloaded_path", downloadedPath ?: oldDownloaded)
                    put("updated_at_ms", System.currentTimeMillis())
                }
            helper.writableDatabase.insertWithOnConflict(
                "podcast_episode_state",
                null,
                values,
                SQLiteDatabase.CONFLICT_REPLACE,
            )
        }
    }

    fun enqueueOfflineAction(
        actionType: String,
        payloadJson: String,
    ) {
        synchronized(lock) {
            val values =
                ContentValues().apply {
                    put("action_type", actionType)
                    put("payload_json", payloadJson)
                    put("created_at_ms", System.currentTimeMillis())
                }
            helper.writableDatabase.insert("offline_action_queue", null, values)
        }
    }

    fun pendingOfflineActions(limit: Int = 50): List<JSONObject> =
        synchronized(lock) {
            val out = ArrayList<JSONObject>()
            val now = System.currentTimeMillis()
            helper.readableDatabase
                .rawQuery(
                    "SELECT id, action_type, payload_json, attempts FROM offline_action_queue " +
                        "WHERE status = 'pending' AND next_attempt_at_ms <= ? ORDER BY id ASC LIMIT ?",
                    arrayOf(now.toString(), limit.toString()),
                ).use { cursor ->
                    while (cursor.moveToNext()) {
                        out.add(
                            JSONObject().apply {
                                put("id", cursor.getLong(0))
                                put("action_type", cursor.getString(1))
                                put("payload_json", cursor.getString(2))
                                put("attempts", cursor.getInt(3))
                            },
                        )
                    }
                }
            out
        }

    fun markOfflineAction(
        id: Long,
        status: String,
        error: String?,
        retryAtMs: Long,
    ) {
        synchronized(lock) {
            helper.writableDatabase.execSQL(
                "UPDATE offline_action_queue SET status = ?, attempts = attempts + 1, " +
                    "last_error = ?, next_attempt_at_ms = ? WHERE id = ?",
                arrayOf(status, error, retryAtMs.toString(), id.toString()),
            )
        }
    }

    fun offlineQueueCount(): Int =
        synchronized(lock) {
            helper.readableDatabase
                .rawQuery(
                    "SELECT COUNT(*) FROM offline_action_queue WHERE status IN ('pending', 'running')",
                    null,
                ).use { cursor -> if (cursor.moveToFirst()) cursor.getInt(0) else 0 }
        }

    companion object {
        const val DATABASE_NAME = "omnimusic_native.sqlite"
        private const val MIGRATION_DIR = "db_migrations"
        private const val BACKUP_DIR = "db_backups"
        private val lock = Any()
        private val versionRegex = Regex("""^(\d+)_.*\.sql$""")

        @Volatile
        private var instance: OmniDatabase? = null

        fun get(context: Context): OmniDatabase {
            instance?.let { return it }
            synchronized(this) {
                instance?.let { return it }
                val appContext = context.applicationContext
                register(appContext)
                backupBeforeUpgrade(appContext)
                return OmniDatabase(appContext).also { instance = it }
            }
        }

        private fun migrationFiles(context: Context): List<Pair<Int, String>> {
            val names =
                context.assets
                    .list(MIGRATION_DIR)
                    ?.toList()
                    .orEmpty()
            return names
                .mapNotNull { name ->
                    val match = versionRegex.matchEntire(name) ?: return@mapNotNull null
                    match.groupValues[1].toInt() to name
                }.sortedBy { it.first }
        }

        fun latestVersion(context: Context): Int = migrationFiles(context).maxOfOrNull { it.first } ?: 1

        private fun backupBeforeUpgrade(context: Context) {
            val dbFile = context.getDatabasePath(DATABASE_NAME)
            if (!dbFile.exists()) return
            var current = 0
            try {
                SQLiteDatabase.openDatabase(dbFile.absolutePath, null, SQLiteDatabase.OPEN_READONLY).use { db ->
                    current = db.version
                }
            } catch (_: Exception) {
                return
            }
            val latest = latestVersion(context)
            if (current <= 0 || current >= latest) return
            val backupDir = File(context.filesDir, BACKUP_DIR).apply { mkdirs() }
            val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
            val target = File(backupDir, "omnimusic-pre-migration-$stamp.sqlite")
            dbFile.copyTo(target, overwrite = true)
            for (suffix in listOf("-wal", "-shm")) {
                val sidecar = File(dbFile.absolutePath + suffix)
                if (sidecar.exists()) sidecar.copyTo(File(target.absolutePath + suffix), overwrite = true)
            }
            target.parentFile
                ?.listFiles()
                ?.filter { it.name.startsWith("omnimusic-pre-migration-") && it.name.endsWith(".sqlite") }
                ?.sortedByDescending { it.lastModified() }
                ?.drop(3)
                ?.forEach { it.delete() }
        }

        private fun supportsFts5(db: SQLiteDatabase): Boolean =
            try {
                db.execSQL("CREATE VIRTUAL TABLE IF NOT EXISTS temp.__omnimusic_fts5_probe USING fts5(x)")
                db.execSQL("DROP TABLE IF EXISTS temp.__omnimusic_fts5_probe")
                true
            } catch (_: Exception) {
                false
            }

        private fun applyMigrations(
            db: SQLiteDatabase,
            fromVersion: Int,
            toVersion: Int,
        ) {
            val context = dbContext ?: return
            val migrations = migrationFiles(context).filter { it.first > fromVersion && it.first <= toVersion }
            val fts5Available = supportsFts5(db)
            db.beginTransaction()
            try {
                for ((version, name) in migrations) {
                    val sql =
                        context.assets
                            .open("$MIGRATION_DIR/$name")
                            .bufferedReader(Charsets.UTF_8)
                            .use { it.readText() }
                    for (statement in splitSqlStatements(sql)) {
                        // API 26-29 system SQLite may ship without FTS5; skip only the FTS5
                        // virtual table/triggers so every other shared table still applies.
                        if (!fts5Available && statement.contains("tracks_fts", ignoreCase = true)) {
                            continue
                        }
                        db.execSQL(statement)
                    }
                    val values =
                        ContentValues().apply {
                            put("version", version)
                            put("name", name)
                            put("applied_at_ms", System.currentTimeMillis())
                        }
                    db.insertWithOnConflict("schema_migrations", null, values, SQLiteDatabase.CONFLICT_REPLACE)
                }
                if (migrations.isNotEmpty()) {
                    db.execSQL("PRAGMA user_version = ${migrations.last().first}")
                }
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
        }

        @Volatile
        private var dbContext: Context? = null

        fun register(context: Context) {
            dbContext = context.applicationContext
        }
    }
}

/**
 * Splits a SQLite migration script into single statements.
 *
 * Handles line comments, single/double/backtick quoted text and `CREATE TRIGGER ... BEGIN ... END;`
 * blocks (inner semicolons are kept inside the trigger statement). Pure Kotlin for JVM tests.
 */
internal fun splitSqlStatements(script: String): List<String> {
    val statements = ArrayList<String>()
    val current = StringBuilder()
    var inSingle = false
    var inDouble = false
    var inBacktick = false
    var inLineComment = false
    var inBlockComment = false
    var triggerDepth = 0
    var isTrigger = false
    var index = 0
    while (index < script.length) {
        val ch = script[index]
        val next = if (index + 1 < script.length) script[index + 1] else '\u0000'
        if (inLineComment) {
            if (ch == '\n') inLineComment = false
            index += 1
            continue
        }
        if (inBlockComment) {
            if (ch == '*' && next == '/') {
                inBlockComment = false
                index += 2
            } else {
                index += 1
            }
            continue
        }
        if (!inSingle && !inDouble && !inBacktick) {
            if (ch == '-' && next == '-') {
                inLineComment = true
                index += 2
                continue
            }
            if (ch == '/' && next == '*') {
                inBlockComment = true
                index += 2
                continue
            }
        }
        if (ch == '\'' && !inDouble && !inBacktick) {
            inSingle = !inSingle
            current.append(ch)
            index += 1
            continue
        }
        if (ch == '"' && !inSingle && !inBacktick) {
            inDouble = !inDouble
            current.append(ch)
            index += 1
            continue
        }
        if (ch == '`' && !inSingle && !inDouble) {
            inBacktick = !inBacktick
            current.append(ch)
            index += 1
            continue
        }
        if (!inSingle && !inDouble && !inBacktick) {
            val trimmed = current.toString().trimStart()
            if (ch.isLetter()) {
                val word = readWord(script, index)
                if (trimmed.isEmpty()) {
                    if (word.equals("CREATE", ignoreCase = true)) {
                        // Wait for TRIGGER keyword below.
                    }
                }
                if (word.equals("TRIGGER", ignoreCase = true) &&
                    trimmed.uppercase(Locale.US).startsWith("CREATE")
                ) {
                    isTrigger = true
                }
                if (isTrigger && word.equals("BEGIN", ignoreCase = true)) triggerDepth += 1
                if (isTrigger &&
                    word.equals("END", ignoreCase = true)
                ) {
                    triggerDepth = (triggerDepth - 1).coerceAtLeast(0)
                }
                current.append(word)
                index += word.length
                continue
            }
            if (ch == ';') {
                val complete =
                    !isTrigger ||
                        (
                            triggerDepth == 0 &&
                                Regex(
                                    """\bEND\s*$""",
                                    RegexOption.IGNORE_CASE,
                                ).containsMatchIn(current.toString().trimEnd())
                        )
                if (complete) {
                    val statement = current.toString().trim()
                    if (statement.isNotEmpty()) statements.add(statement)
                    current.setLength(0)
                    isTrigger = false
                    triggerDepth = 0
                    index += 1
                    continue
                }
            }
        }
        current.append(ch)
        index += 1
    }
    val tail = current.toString().trim()
    if (tail.isNotEmpty()) statements.add(tail)
    return statements
}

private fun readWord(
    script: String,
    start: Int,
): String {
    var end = start
    while (end < script.length && (script[end].isLetter() || script[end] == '_')) end += 1
    return script.substring(start, end)
}
