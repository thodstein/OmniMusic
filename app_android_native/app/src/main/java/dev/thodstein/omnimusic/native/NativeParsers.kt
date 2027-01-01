package dev.thodstein.omnimusic.native

import org.json.JSONArray
import org.json.JSONObject
import java.util.Calendar
import java.util.Locale
import java.util.TimeZone
import kotlin.math.abs

/**
 * Pure Kotlin parsers/builders around the JSON-string UniFFI boundary.
 *
 * Kept free of Android framework classes so every function is covered by JVM unit tests.
 */

internal data class EqSettings(
    val bandsDb: List<Float>,
    val preampDb: Float = 0f,
)

internal object EqDefaults {
    val bandFreqsHz: List<Float> = listOf(31f, 62f, 125f, 250f, 500f, 1000f, 2000f, 4000f, 8000f, 16000f)
    const val BAND_COUNT = 10
    const val MIN_GAIN_DB = -15f
    const val MAX_GAIN_DB = 15f

    data class Preset(
        val id: String,
        val name: String,
        val bandsDb: List<Float>,
    )

    val presets: List<Preset> =
        listOf(
            Preset("flat", "Flat", List(BAND_COUNT) { 0f }),
            Preset("bass", "Bass Boost", listOf(7f, 6f, 4f, 2f, 0f, 0f, 0f, 0f, 0f, 0f)),
            Preset("rock", "Rock", listOf(4f, 3f, 2f, 0f, -1f, 0f, 2f, 3f, 4f, 4f)),
            Preset("pop", "Pop", listOf(-1f, 2f, 4f, 4f, 2f, 0f, -1f, -1f, 0f, 0f)),
            Preset("jazz", "Jazz", listOf(3f, 2f, 0f, 2f, -1f, -1f, 0f, 2f, 3f, 4f)),
            Preset("vocal", "Vocal", listOf(-2f, -1f, 0f, 2f, 4f, 4f, 3f, 1f, 0f, 0f)),
            Preset("treble", "Treble", listOf(0f, 0f, 0f, 0f, 0f, 0f, 2f, 4f, 5f, 6f)),
        )

    fun flat(): EqSettings = EqSettings(List(BAND_COUNT) { 0f }, 0f)

    /** Parses `eq_bands_db` and `preamp_db` out of a Rust DspConfig JSON (or EqSettings JSON). */
    fun parseConfig(json: String?): EqSettings {
        if (json.isNullOrBlank()) return flat()
        return try {
            val obj = JSONObject(json)
            val array = obj.optJSONArray("eq_bands_db")
            val bands =
                if (array == null) {
                    List(BAND_COUNT) { 0f }
                } else {
                    List(BAND_COUNT) { index ->
                        array.optDouble(index, 0.0).toFloat().coerceIn(MIN_GAIN_DB, MAX_GAIN_DB)
                    }
                }
            val preamp =
                obj.optDouble("preamp_db", 0.0).toFloat().let { preampDb ->
                    if (preampDb.isFinite()) preampDb.coerceIn(-12f, 12f) else 0f
                }
            EqSettings(bands, preamp)
        } catch (_: Exception) {
            flat()
        }
    }

    /** Merges band gains/preamp into a Rust `dsp_default_config_json` payload, preserving other fields. */
    fun mergeIntoDspConfig(
        defaultConfigJson: String,
        settings: EqSettings,
    ): String {
        val obj =
            try {
                JSONObject(defaultConfigJson)
            } catch (_: Exception) {
                JSONObject()
            }
        val bands = JSONArray()
        for (index in 0 until BAND_COUNT) {
            bands.put(
                settings.bandsDb
                    .getOrElse(index) { 0f }
                    .coerceIn(MIN_GAIN_DB, MAX_GAIN_DB)
                    .toDouble(),
            )
        }
        obj.put("eq_bands_db", bands)
        obj.put("preamp_db", settings.preampDb.coerceIn(-12f, 12f).toDouble())
        return obj.toString()
    }

    /** Maps 10-band config gains to an arbitrary device equalizer band layout by nearest center frequency. */
    fun mapToDeviceBands(
        configBandsDb: List<Float>,
        deviceFreqsHz: List<Float>,
        configFreqsHz: List<Float> = bandFreqsHz,
    ): List<Float> {
        if (deviceFreqsHz.isEmpty() || configBandsDb.isEmpty()) return emptyList()
        return deviceFreqsHz.map { deviceFreq ->
            var bestIndex = 0
            var bestDistance = Float.MAX_VALUE
            for (index in configFreqsHz.indices) {
                val distance = abs(configFreqsHz[index] - deviceFreq)
                if (distance < bestDistance) {
                    bestDistance = distance
                    bestIndex = index
                }
            }
            configBandsDb.getOrElse(bestIndex) { 0f }.coerceIn(MIN_GAIN_DB, MAX_GAIN_DB)
        }
    }

    fun isActive(settings: EqSettings): Boolean =
        abs(settings.preampDb) > 0.05f || settings.bandsDb.any { abs(it) > 0.05f }
}

internal data class ImportedTrack(
    val id: String?,
    val title: String,
    val artists: List<String>,
    val album: String? = null,
    val durationMs: Long = 0L,
    val isrc: String? = null,
    val youtubeId: String? = null,
    val localPath: String? = null,
    val isExplicit: Boolean = false,
    val score: Int = 0,
    val sourceHints: Map<String, String> = emptyMap(),
)

internal data class ImportReportData(
    val source: String,
    val playlistName: String?,
    val total: Int,
    val matched: Int,
    val tracks: List<ImportedTrack>,
    val errors: List<String>,
) {
    fun suggestedPlaylistName(): String {
        val explicit = playlistName?.trim().orEmpty()
        if (explicit.isNotEmpty()) return explicit
        return "Import ${source.trim().ifEmpty { "playlist" }}"
    }
}

/**
 * Converts stored podcast subscription rows (`podcast_subscriptions`) into the
 * `Vec<PodcastShow>` JSON expected by the Rust OPML exporter.
 */
internal fun buildPodcastShowsJson(subscriptions: List<JSONObject>): String {
    val shows = JSONArray()
    val seen = HashSet<String>()
    for (sub in subscriptions) {
        val feedUrl = sub.optString("feed_url").trim()
        if (feedUrl.isEmpty() || !seen.add(feedUrl)) continue
        val title = sub.optString("title").trim().ifEmpty { feedUrl }
        val artwork = sub.optString("artwork_url").trim().takeIf { it.isNotEmpty() }
        shows.put(
            JSONObject()
                .put("id", sub.optString("id").trim().ifEmpty { "feed:$feedUrl" })
                .put("title", title)
                .put("author", sub.optString("author").trim())
                .put("feed_url", feedUrl)
                .put("artwork_url", artwork ?: JSONObject.NULL)
                .put("description", sub.optString("description"))
                .put("episode_count", 0),
        )
    }
    return shows.toString()
}

internal fun parseImportReport(json: String): ImportReportData {
    val root = JSONObject(json)
    val items = root.optJSONArray("items")
    val tracks = ArrayList<ImportedTrack>()
    if (items != null) {
        for (i in 0 until items.length()) {
            val item = items.optJSONObject(i) ?: continue
            val matched = item.optJSONObject("matched") ?: continue
            val parsed = parseCanonicalTrack(matched) ?: continue
            tracks.add(parsed.copy(score = item.optInt("score", 0)))
        }
    }
    val errors = ArrayList<String>()
    root.optJSONArray("source_errors")?.let { array ->
        for (i in 0 until array.length()) {
            array.optString(i).takeIf { it.isNotBlank() }?.let { errors.add(it) }
        }
    }
    return ImportReportData(
        source = root.optString("source").trim(),
        playlistName = root.optStringOrNull("playlist_name"),
        total = root.optInt("total", 0),
        matched = root.optInt("matched", tracks.size),
        tracks = tracks,
        errors = errors,
    )
}

internal fun parseCanonicalTrack(obj: JSONObject): ImportedTrack? {
    val title = obj.optString("title").trim()
    if (title.isEmpty()) return null
    val artists = ArrayList<String>()
    obj.optJSONArray("artists")?.let { array ->
        for (i in 0 until array.length()) {
            val artist = array.optString(i).trim()
            if (artist.isNotEmpty()) artists.add(artist)
        }
    }
    val hints = obj.optJSONObject("source_hints") ?: obj.optJSONObject("sourceHints")
    val youtubeId = hints?.optStringOrNull("youtube") ?: obj.optStringOrNull("youtube_id")
    val sourceHints = LinkedHashMap<String, String>()
    hints?.let { sourceHints.putAll(parseSourceHints(it.toString())) }
    youtubeId?.trim()?.takeIf { it.isNotEmpty() && !it.contains("://") }?.let {
        sourceHints["youtube"] = it
    }
    return ImportedTrack(
        id = obj.optStringOrNull("id"),
        title = title,
        artists = artists,
        album = obj.optStringOrNull("album"),
        durationMs = obj.optLong("duration_ms", obj.optLong("durationMs", 0L)).coerceAtLeast(0L),
        isrc = obj.optStringOrNull("isrc"),
        youtubeId = youtubeId,
        localPath = obj.optStringOrNull("local_path"),
        isExplicit = obj.optBoolean("is_explicit", false),
        sourceHints = sourceHints,
    )
}

/** Parses `Vec<CanonicalTrack>` JSON returned by OpenSubsonic search/album methods. */
internal fun parseCanonicalTrackList(json: String): List<ImportedTrack> {
    val array =
        try {
            JSONArray(json)
        } catch (_: Exception) {
            return emptyList()
        }
    val out = ArrayList<ImportedTrack>(array.length())
    for (i in 0 until array.length()) {
        val obj = array.optJSONObject(i) ?: continue
        parseCanonicalTrack(obj)?.let { out.add(it) }
    }
    return out
}

/**
 * Encodes canonical track JSON with every required `CanonicalTrack` field so Rust
 * `library_audit_json` can deserialize it (serde rejects missing fields).
 */
internal fun buildCanonicalTracksJson(tracks: List<ImportedTrack>): String {
    val array = JSONArray()
    for (track in tracks) {
        val obj = JSONObject()
        obj.put("id", track.id ?: track.title.hashCode().toString())
        obj.put("title", track.title)
        obj.put("artists", JSONArray().apply { track.artists.forEach { put(it) } })
        obj.put("album", track.album ?: JSONObject.NULL)
        obj.put("year", JSONObject.NULL)
        obj.put("track_number", JSONObject.NULL)
        obj.put("duration_ms", track.durationMs)
        obj.put("isrc", track.isrc ?: JSONObject.NULL)
        obj.put("is_explicit", track.isExplicit)
        obj.put("has_clean_version", false)
        obj.put("cover_url", JSONObject.NULL)
        obj.put("local_cover_path", JSONObject.NULL)
        obj.put("local_path", track.localPath ?: JSONObject.NULL)
        obj.put("cache_status", "none")
        obj.put("bitrate_kbps", JSONObject.NULL)
        obj.put("container", JSONObject.NULL)
        obj.put("codec", JSONObject.NULL)
        obj.put("added_at_ms", 0L)
        obj.put(
            "source_hints",
            JSONObject().apply {
                for ((key, value) in track.sourceHints) {
                    val cleanKey = key.trim()
                    val cleanValue = value.trim()
                    if (cleanKey.isNotEmpty() && cleanValue.isNotEmpty() && !cleanValue.contains("://")) {
                        put(cleanKey, cleanValue)
                    }
                }
                track.youtubeId
                    ?.trim()
                    ?.takeIf { it.isNotBlank() && !it.contains("://") }
                    ?.let { put("youtube", it) }
            },
        )
        obj.put("cue", JSONObject.NULL)
        array.put(obj)
    }
    return array.toString()
}

internal data class SyncedLyricLine(
    val timestampMs: Long,
    val text: String,
)

internal data class LyricsData(
    val plain: String?,
    val lines: List<SyncedLyricLine>,
    val translationPlain: String?,
    val translationLines: List<SyncedLyricLine>,
    val provider: String?,
    val language: String?,
)

internal fun parseSyncedLines(json: String?): List<SyncedLyricLine> {
    if (json.isNullOrBlank()) return emptyList()
    val array =
        try {
            JSONArray(json)
        } catch (_: Exception) {
            return emptyList()
        }
    val out = ArrayList<SyncedLyricLine>(array.length())
    for (i in 0 until array.length()) {
        val obj = array.optJSONObject(i) ?: continue
        val text = obj.optString("text")
        if (text.isBlank()) continue
        out.add(SyncedLyricLine(obj.optLong("timestamp_ms", 0L).coerceAtLeast(0L), text))
    }
    return out
}

internal fun parseLyricsBundle(json: String): LyricsData? {
    val root =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            return null
        }
    val lyrics = root.optJSONObject("lyrics")
    val translation = root.optJSONObject("translation")
    if (lyrics == null && translation == null) return null
    return LyricsData(
        plain = lyrics?.optStringOrNull("plain"),
        lines = parseSyncedLines(lyrics?.optJSONArray("synced")?.toString()),
        translationPlain = translation?.optStringOrNull("plain"),
        translationLines = parseSyncedLines(translation?.optJSONArray("synced")?.toString()),
        provider = lyrics?.optStringOrNull("provider"),
        language = lyrics?.optStringOrNull("language"),
    )
}

internal data class ChordSheetData(
    val title: String,
    val artist: String,
    val originalKey: String?,
    val content: String,
    val format: String,
    val source: String,
    val diagrams: List<String>,
)

internal fun parseChordSheet(json: String): ChordSheetData? {
    val obj =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            return null
        }
    val content = obj.optString("content")
    val title = obj.optString("title")
    if (content.isBlank() && title.isBlank()) return null
    val diagrams = ArrayList<String>()
    obj.optJSONArray("diagrams")?.let { array ->
        for (i in 0 until array.length()) {
            val diagram = array.optJSONObject(i) ?: continue
            val name = diagram.optString("name").trim()
            if (name.isNotEmpty()) diagrams.add(name)
        }
    }
    return ChordSheetData(
        title = title,
        artist = obj.optString("artist"),
        originalKey = obj.optStringOrNull("original_key"),
        content = content,
        format = obj.optString("format", "chordpro"),
        source = obj.optString("source"),
        diagrams = diagrams,
    )
}

internal data class DownloadOutcomeData(
    val outputPath: String,
    val bytes: Long,
    val codec: String,
    val bitrateKbps: Int,
    val sourceId: String,
)

internal fun parseDownloadOutcome(json: String): DownloadOutcomeData? {
    val obj =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            return null
        }
    val path = obj.optStringOrNull("output_path") ?: return null
    return DownloadOutcomeData(
        outputPath = path,
        bytes = obj.optLong("bytes", 0L),
        codec = obj.optString("codec"),
        bitrateKbps = obj.optInt("bitrate_kbps", 0),
        sourceId = obj.optString("source_id"),
    )
}

internal data class StorageReportData(
    val cacheBytes: Long,
    val downloadsBytes: Long,
    val recordingsBytes: Long,
    val coversBytes: Long,
    val dbBytes: Long,
    val quotaBytes: Long,
    val entryCount: Int,
)

internal fun parseStorageReport(json: String): StorageReportData {
    val obj =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            JSONObject()
        }
    return StorageReportData(
        cacheBytes = obj.optLong("cache_bytes", 0L),
        downloadsBytes = obj.optLong("downloads_bytes", 0L),
        recordingsBytes = obj.optLong("recordings_bytes", 0L),
        coversBytes = obj.optLong("covers_bytes", 0L),
        dbBytes = obj.optLong("db_bytes", 0L),
        quotaBytes = obj.optLong("quota_bytes", 0L),
        entryCount = obj.optJSONArray("entries")?.length() ?: 0,
    )
}

internal data class AuditReportData(
    val totalTracks: Int,
    val duplicateGroups: List<String>,
    val issueLines: List<String>,
)

internal fun parseAuditReport(json: String): AuditReportData {
    val obj =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            JSONObject()
        }
    val duplicates = ArrayList<String>()
    obj.optJSONArray("duplicates")?.let { array ->
        for (i in 0 until array.length()) {
            val group = array.optJSONObject(i) ?: continue
            val reason = group.optString("reason")
            val ids = group.optJSONArray("track_ids")
            val count = ids?.length() ?: 0
            duplicates.add("$reason ($count)")
        }
    }
    val issues = ArrayList<String>()
    obj.optJSONArray("issues")?.let { array ->
        for (i in 0 until array.length()) {
            val issue = array.optJSONObject(i) ?: continue
            val trackId = issue.optString("track_id")
            val kind = issue.optString("issue")
            issues.add("$kind: $trackId")
        }
    }
    return AuditReportData(
        totalTracks = obj.optInt("total_tracks", 0),
        duplicateGroups = duplicates,
        issueLines = issues,
    )
}

internal data class UpdateCheckData(
    val updateAvailable: Boolean,
    val latestVersion: String?,
    val tag: String?,
    val changelog: String?,
    val assetUrl: String?,
    val assetSha256: String?,
    val detail: String,
)

internal fun parseUpdateCheck(json: String): UpdateCheckData {
    val obj =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            JSONObject()
        }
    val latest = obj.optJSONObject("latest")
    return UpdateCheckData(
        updateAvailable = obj.optBoolean("update_available", false),
        latestVersion = latest?.optStringOrNull("version"),
        tag = latest?.optStringOrNull("tag"),
        changelog = latest?.optStringOrNull("changelog"),
        assetUrl = obj.optStringOrNull("platform_asset_url") ?: latest?.optStringOrNull("android_url"),
        assetSha256 = obj.optStringOrNull("platform_sha256") ?: latest?.optStringOrNull("android_sha256"),
        detail = obj.optString("detail"),
    )
}

internal data class UpdateDownloadData(
    val path: String,
    val bytes: Long,
    val sha256: String,
    val verified: Boolean,
)

internal fun parseUpdateDownload(json: String): UpdateDownloadData? {
    val obj =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            return null
        }
    return UpdateDownloadData(
        path = obj.optString("path"),
        bytes = obj.optLong("bytes", 0L),
        sha256 = obj.optString("sha256"),
        verified = obj.optBoolean("verified", false),
    )
}

internal data class SyncSessionData(
    val username: String,
    val token: String,
    val serverUrl: String,
    val expiresAtMs: Long?,
) {
    val isValid: Boolean get() = token.isNotBlank() && serverUrl.isNotBlank()
}

internal fun parseSyncSession(json: String?): SyncSessionData? {
    if (json.isNullOrBlank()) return null
    val obj =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            return null
        }
    val session =
        SyncSessionData(
            username = obj.optString("username"),
            token = obj.optString("token"),
            serverUrl = obj.optString("server_url"),
            expiresAtMs =
                if (obj.has("expires_at_ms") &&
                    !obj.isNull("expires_at_ms")
                ) {
                    obj.optLong("expires_at_ms")
                } else {
                    null
                },
        )
    return session.takeIf { it.isValid }
}

internal data class SyncKeysData(
    val authHashHex: String,
    val encryptionKeyHex: String,
)

internal fun parseSyncKeys(json: String): SyncKeysData? {
    val obj =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            return null
        }
    val keys =
        SyncKeysData(
            authHashHex = obj.optString("auth_hash_hex"),
            encryptionKeyHex = obj.optString("encryption_key_hex"),
        )
    return keys.takeIf { it.encryptionKeyHex.isNotBlank() }
}

internal data class SyncDocumentData(
    val collection: String,
    val entityId: String,
    val payloadJson: String,
    val updatedAtMs: Long,
    val deleted: Boolean,
)

internal fun parseSyncDocuments(json: String?): List<SyncDocumentData> {
    if (json.isNullOrBlank()) return emptyList()
    val array =
        try {
            JSONArray(json)
        } catch (_: Exception) {
            return emptyList()
        }
    val out = ArrayList<SyncDocumentData>(array.length())
    for (i in 0 until array.length()) {
        val obj = array.optJSONObject(i) ?: continue
        val collection = obj.optString("collection").trim()
        val entityId = obj.optString("entity_id").trim()
        if (collection.isEmpty() || entityId.isEmpty()) continue
        out.add(
            SyncDocumentData(
                collection = collection,
                entityId = entityId,
                payloadJson = obj.optString("payload_json"),
                updatedAtMs = obj.optLong("updated_at_ms", 0L),
                deleted = obj.optBoolean("deleted", false),
            ),
        )
    }
    return out
}

internal fun buildSyncDocumentsJson(documents: List<SyncDocumentData>): String {
    val array = JSONArray()
    for (doc in documents) {
        array.put(
            JSONObject().apply {
                put("collection", doc.collection)
                put("entity_id", doc.entityId)
                put("payload_json", doc.payloadJson)
                put("updated_at_ms", doc.updatedAtMs)
                put("deleted", doc.deleted)
            },
        )
    }
    return array.toString()
}

/**
 * Builds sync documents for local favorites from the legacy JSON array stored in settings.
 * Every favorite becomes one LWW document in the `favorites` collection.
 */
internal fun buildFavoriteSyncDocuments(
    favoritesJson: String?,
    nowMs: Long,
    devicePrefix: String = "android",
): List<SyncDocumentData> {
    if (favoritesJson.isNullOrBlank()) return emptyList()
    val array =
        try {
            JSONArray(favoritesJson)
        } catch (_: Exception) {
            return emptyList()
        }
    val out = ArrayList<SyncDocumentData>(array.length())
    for (i in 0 until array.length()) {
        val item = array.optJSONObject(i) ?: continue
        val mediaId = item.optString("mediaId").takeIf { it.isNotBlank() } ?: continue
        out.add(
            SyncDocumentData(
                collection = "favorites",
                entityId = mediaId,
                payloadJson = item.toString(),
                updatedAtMs = nowMs,
                deleted = false,
            ),
        )
    }
    if (out.isEmpty()) return out
    return out.map { it.copy(entityId = it.entityId.ifBlank { "$devicePrefix:$nowMs" }) }
}

internal data class IcyEventData(
    val rawTitle: String,
    val artist: String?,
    val track: String?,
    val timestampMs: Long,
)

internal fun parseIcyEvent(json: String): IcyEventData? {
    val obj =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            return null
        }
    if (obj.length() == 0) return null
    return IcyEventData(
        rawTitle = obj.optString("raw_title"),
        artist = obj.optStringOrNull("parsed_artist"),
        track = obj.optStringOrNull("parsed_track"),
        timestampMs = obj.optLong("timestamp_ms", 0L),
    )
}

internal data class RecordingStatusData(
    val stationId: String,
    val path: String,
    val bytes: Long,
    val active: Boolean,
)

internal fun parseRecordingStatus(json: String): RecordingStatusData? {
    if (json.isBlank() || json.trim() == "null") return null
    val obj =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            return null
        }
    val stationId = obj.optString("station_id")
    if (stationId.isBlank()) return null
    return RecordingStatusData(
        stationId = stationId,
        path = obj.optString("path"),
        bytes = obj.optLong("bytes", 0L),
        active = obj.optBoolean("active", false),
    )
}

internal data class TrackFeaturesData(
    val bpm: Float?,
    val camelot: String?,
    val energy: Float?,
)

internal fun parseTrackFeatures(json: String): TrackFeaturesData {
    val obj =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            JSONObject()
        }
    return TrackFeaturesData(
        bpm = if (obj.has("bpm") && !obj.isNull("bpm")) obj.optDouble("bpm").toFloat() else null,
        camelot = obj.optStringOrNull("camelot"),
        energy = if (obj.has("energy") && !obj.isNull("energy")) obj.optDouble("energy").toFloat() else null,
    )
}

internal data class QrMatrixData(
    val size: Int,
    val modules: List<Int>,
) {
    fun isDark(
        x: Int,
        y: Int,
    ): Boolean {
        if (x !in 0 until size || y !in 0 until size) return false
        return modules.getOrNull(y * size + x) == 1
    }
}

internal fun parseQrMatrix(json: String): QrMatrixData? {
    val obj =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            return null
        }
    val size = obj.optInt("size", 0)
    val array = obj.optJSONArray("modules") ?: return null
    if (size <= 0) return null
    val modules = ArrayList<Int>(array.length())
    for (i in 0 until array.length()) {
        modules.add(array.optInt(i, 0))
    }
    return QrMatrixData(size, modules)
}

/** Next occurrence of an alarm (hour:minute, days_mask bits: 0=Mon..6=Sun) strictly after now. */
internal fun nextAlarmTriggerMs(
    hour: Int,
    minute: Int,
    daysMask: Int,
    nowMs: Long,
    zone: TimeZone = TimeZone.getDefault(),
): Long? {
    if (hour !in 0..23 || minute !in 0..59) return null
    if (daysMask and 0x7F == 0) return null
    val calendar = Calendar.getInstance(zone)
    calendar.timeInMillis = nowMs
    calendar.set(Calendar.HOUR_OF_DAY, hour)
    calendar.set(Calendar.MINUTE, minute)
    calendar.set(Calendar.SECOND, 0)
    calendar.set(Calendar.MILLISECOND, 0)
    if (calendar.timeInMillis <= nowMs) {
        calendar.add(Calendar.DAY_OF_YEAR, 1)
    }
    for (offset in 0..8) {
        val dayIndex = (calendar.get(Calendar.DAY_OF_WEEK) + 5) % 7 // Mon=0..Sun=6
        if (daysMask and (1 shl dayIndex) != 0) {
            return calendar.timeInMillis
        }
        calendar.add(Calendar.DAY_OF_YEAR, 1)
    }
    return null
}

internal fun formatBytes(bytes: Long): String {
    val units = listOf("Б", "КБ", "МБ", "ГБ")
    var value = bytes.coerceAtLeast(0L).toDouble()
    var index = 0
    while (value >= 1024.0 && index < units.lastIndex) {
        value /= 1024.0
        index++
    }
    return if (index == 0) {
        String.format(Locale.US, "%.0f %s", value, units[index])
    } else {
        String.format(Locale.US, "%.1f %s", value, units[index])
    }
}

internal fun formatLyricTimestamp(ms: Long): String {
    val totalSeconds = (ms.coerceAtLeast(0L) / 1000L)
    val minutes = totalSeconds / 60L
    val seconds = totalSeconds % 60L
    return String.format(Locale.US, "%d:%02d", minutes, seconds)
}

private fun JSONObject.optStringOrNull(key: String): String? {
    if (!has(key) || isNull(key)) return null
    return optString(key).trim().takeIf { it.isNotEmpty() && it != "null" }
}
