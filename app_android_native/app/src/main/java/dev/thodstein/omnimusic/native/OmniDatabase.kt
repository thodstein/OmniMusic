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
