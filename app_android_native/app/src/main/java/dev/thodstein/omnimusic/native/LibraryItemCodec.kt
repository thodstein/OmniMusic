package dev.thodstein.omnimusic.native

import org.json.JSONObject

/**
 * Persistent metadata for a favorite / recent item.
 *
 * Stream URLs and headers are intentionally absent; only stable metadata, source hints and
 * local `file://` locations are stored so remote items are re-resolved on every play.
 */
internal data class StoredMediaItem(
    val mediaId: String,
    val title: String? = null,
    val artist: String? = null,
    val album: String? = null,
    val durationMs: Long = 0L,
    val artworkUri: String? = null,
    val explicit: Boolean = false,
    val clipStartMs: Long = 0L,
    val clipEndMs: Long = 0L,
    val uri: String? = null,
    val youtubeId: String? = null,
    val isrc: String? = null,
    val sourceHints: Map<String, String> = emptyMap(),
)

internal object LibraryItemCodec {
    fun encode(item: StoredMediaItem): JSONObject {
        val obj = JSONObject()
        obj.put("mediaId", item.mediaId)
        item.title
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?.let { obj.put("title", it) }
        item.artist
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?.let { obj.put("artist", it) }
        item.album
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?.let { obj.put("album", it) }
        if (item.durationMs > 0L) {
            obj.put("durationMs", item.durationMs)
        }
        item.artworkUri
            ?.trim()
            ?.takeIf { isPersistableArtworkUri(it) }
            ?.let { obj.put("artworkUri", it) }
        // Never persist remote stream URLs (or headers). Only local file URIs are stable.
        item.uri
            ?.trim()
            ?.takeIf { LocalUriPolicy.isLocalFileUri(it) }
            ?.let { obj.put("uri", it) }
        obj.put("explicit", item.explicit)
        if (item.clipStartMs > 0L) {
            obj.put("clipStartMs", item.clipStartMs)
        }
        if (item.clipEndMs > 0L) {
            obj.put("clipEndMs", item.clipEndMs)
        }
        val youtubeId =
            item.youtubeId?.trim()?.takeIf { it.isNotEmpty() }
                ?: MediaIds.ytmVideoId(item.mediaId)?.trim()?.takeIf { it.isNotEmpty() }
        if (youtubeId != null) {
            obj.put("youtubeId", youtubeId)
        }
        item.isrc
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?.let { obj.put("isrc", it) }
        encodeSourceHints(item.sourceHints)?.let { obj.put("sourceHints", it) }
        return obj
    }

    fun decode(obj: JSONObject): StoredMediaItem? {
        val mediaId = obj.optString("mediaId").trim()
        if (mediaId.isEmpty() || mediaId == "null") return null
        val legacyUri = obj.optStringOrNull("uri")
        val safeUri = legacyUri?.takeIf { LocalUriPolicy.isLocalFileUri(it) }
        val youtubeId =
            obj.optStringOrNull("youtubeId")
                ?: MediaIds.ytmVideoId(mediaId)?.trim()?.takeIf { it.isNotEmpty() }
        return StoredMediaItem(
            mediaId = mediaId,
            title = obj.optStringOrNull("title"),
            artist = obj.optStringOrNull("artist"),
            album = obj.optStringOrNull("album"),
            durationMs = obj.optLong("durationMs", 0L).coerceAtLeast(0L),
            artworkUri = obj.optStringOrNull("artworkUri")?.takeIf { isPersistableArtworkUri(it) },
            explicit = obj.optBoolean("explicit", false),
            clipStartMs = obj.optLong("clipStartMs", 0L).coerceAtLeast(0L),
            clipEndMs = obj.optLong("clipEndMs", 0L).coerceAtLeast(0L),
            uri = safeUri,
            youtubeId = youtubeId,
            isrc = obj.optStringOrNull("isrc"),
            sourceHints =
                parseSourceHints(
                    obj.optStringOrNull("sourceHints") ?: obj.optStringOrNull("source_hints"),
                ),
        )
    }

    fun encodeItems(items: List<StoredMediaItem>): String {
        val array = org.json.JSONArray()
        for (item in items) {
            array.put(encode(item))
        }
        return array.toString()
    }

    fun decodeItems(raw: String?): List<StoredMediaItem> {
        if (raw.isNullOrBlank()) return emptyList()
        return try {
            val array = org.json.JSONArray(raw)
            val out = ArrayList<StoredMediaItem>(array.length())
            for (i in 0 until array.length()) {
                val obj = array.optJSONObject(i) ?: continue
                decode(obj)?.let { out.add(it) }
            }
            out
        } catch (_: Exception) {
            emptyList()
        }
    }

    private fun isPersistableArtworkUri(uri: String): Boolean {
        val trimmed = uri.trim()
        return LocalUriPolicy.isContentUri(trimmed) || LocalUriPolicy.isLocalFileUri(trimmed)
    }

    private fun JSONObject.optStringOrNull(key: String): String? =
        optString(key).trim().takeIf { it.isNotEmpty() && it != "null" }
}

/**
 * Pure builder for [TrackRecord] from media metadata fields.
 *
 * `localPath` is derived only from `file://` URIs: an `https://.../videoplayback` URI is a
 * transient stream URL and must never be stored as a local path.
 */
internal fun trackRecordFromMediaFields(
    mediaId: String,
    title: String?,
    artist: String?,
    album: String?,
    durationMs: Long,
    explicit: Boolean,
    uri: String?,
    youtubeId: String? = null,
    isrc: String? = null,
    sourceHints: Map<String, String> = emptyMap(),
): TrackRecord {
    val artists =
        artist
            .orEmpty()
            .split(",")
            .map { it.trim() }
            .filter { it.isNotEmpty() }
    val localPath = LocalUriPolicy.localPathFromFileUri(uri)
    val resolvedYoutubeId =
        youtubeId?.trim()?.takeIf { it.isNotEmpty() }
            ?: MediaIds.ytmVideoId(mediaId)?.trim()?.takeIf { it.isNotEmpty() }
    val mergedHints = LinkedHashMap<String, String>()
    for ((key, value) in sourceHints) {
        val cleanKey = key.trim()
        val cleanValue = value.trim()
        if (cleanKey.isNotEmpty() && cleanValue.isNotEmpty() && !cleanValue.contains("://")) {
            mergedHints[cleanKey] = cleanValue
        }
    }
    if (resolvedYoutubeId != null && !resolvedYoutubeId.contains("://")) {
        mergedHints["youtube"] = resolvedYoutubeId
    }
    return TrackRecord(
        id = mediaId,
        title = title?.trim().orEmpty().ifEmpty { mediaId },
        artists = artists,
        album = album?.trim()?.takeIf { it.isNotEmpty() },
        durationMs = durationMs.coerceAtLeast(0L),
        isrc = isrc?.trim()?.takeIf { it.isNotEmpty() },
        isExplicit = explicit,
        localPath = localPath,
        sourceHints = mergedHints,
    )
}
