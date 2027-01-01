package dev.thodstein.omnimusic.native

import android.net.Uri
import android.os.Bundle
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import dev.thodstein.omnimusic.core.NativeTrack
import org.json.JSONObject
import java.io.File
import java.util.Locale

internal const val EXTRA_IS_EXPLICIT = "dev.thodstein.omnimusic.native.extra.IS_EXPLICIT"
internal const val EXTRA_ISRC = "dev.thodstein.omnimusic.native.extra.ISRC"
internal const val EXTRA_YOUTUBE_ID = "dev.thodstein.omnimusic.native.extra.YOUTUBE_ID"
internal const val EXTRA_SOURCE_HINTS = "dev.thodstein.omnimusic.native.extra.SOURCE_HINTS"

/** Serializes source hints, dropping blanks and URL-like values (no stream URLs are persisted). */
internal fun encodeSourceHints(hints: Map<String, String>): String? {
    val clean = LinkedHashMap<String, String>()
    for ((rawKey, rawValue) in hints) {
        val key = rawKey.trim()
        val value = rawValue.trim()
        if (key.isEmpty() || value.isEmpty() || value.contains("://")) continue
        clean[key] = value
    }
    if (clean.isEmpty()) return null
    val obj = JSONObject()
    for ((key, value) in clean) obj.put(key, value)
    return obj.toString()
}

/** Parses a JSON object of source hints; malformed or URL-like entries are ignored. */
internal fun parseSourceHints(raw: String?): Map<String, String> {
    val text = raw?.trim().orEmpty()
    if (!text.startsWith("{")) return emptyMap()
    val obj = runCatching { JSONObject(text) }.getOrNull() ?: return emptyMap()
    val out = LinkedHashMap<String, String>()
    for (key in obj.keys()) {
        val cleanKey = key.trim()
        val value = obj.optString(key, "").trim()
        if (cleanKey.isEmpty() || value.isEmpty() || value == "null" || value.contains("://")) continue
        out[cleanKey] = value
    }
    return out
}

internal fun sourceHintsFromBundle(extras: Bundle?): Map<String, String> =
    parseSourceHints(extras?.getString(EXTRA_SOURCE_HINTS))

/**
 * Stable media ids shared by the Compose UI, the Browse Tree and the playback service.
 * Root ids never contain a colon, while playable leaves are prefixed by their source.
 */
object MediaIds {
    const val ROOT = "root"

    const val WAVE = "wave"
    const val WAVE_QUICK = "wave:quick"
    const val WAVE_PRESET_ROAD = "wave:preset:road"
    const val WAVE_PRESET_ENERGY = "wave:preset:energy"
    const val WAVE_PRESET_CALM = "wave:preset:calm"

    const val LIBRARY = "library"
    const val LIBRARY_FAVORITES = "library:favorites"
    const val LIBRARY_PLAYLISTS = "library:playlists"
    const val LIBRARY_RECENT = "library:recent"
    const val LIBRARY_OFFLINE = "library:offline"

    const val RADIO = "radio"
    const val SMART_PLAYLISTS = "smart_playlists"
    const val SMART_LONG = "smart_playlists:long"
    const val SMART_CUE = "smart_playlists:cue"
    const val SMART_EXPLICIT = "smart_playlists:explicit"
    const val SMART_LOSSLESS = "smart_playlists:lossless"

    private const val LOCAL_PREFIX = "local:"
    private const val YTM_PREFIX = "ytm:"
    private const val RADIO_PREFIX = "radio:"
    private const val CATALOG_PREFIX = "catalog:"

    fun localTrack(trackId: String): String = LOCAL_PREFIX + trackId

    fun ytmTrack(videoId: String): String = YTM_PREFIX + videoId

    fun radioStation(stationId: String): String = RADIO_PREFIX + stationId

    fun catalogTrack(key: String): String = CATALOG_PREFIX + key

    fun localTrackId(mediaId: String): String? =
        mediaId.takeIf { it.startsWith(LOCAL_PREFIX) }?.removePrefix(LOCAL_PREFIX)

    fun ytmVideoId(mediaId: String): String? = mediaId.takeIf { it.startsWith(YTM_PREFIX) }?.removePrefix(YTM_PREFIX)

    fun radioStationId(mediaId: String): String? =
        mediaId.takeIf { it.startsWith(RADIO_PREFIX) }?.removePrefix(RADIO_PREFIX)

    fun catalogTrackKey(mediaId: String): String? =
        mediaId.takeIf { it.startsWith(CATALOG_PREFIX) }?.removePrefix(CATALOG_PREFIX)
}

internal fun folderMediaItem(
    mediaId: String,
    title: String,
    subtitle: String? = null,
    playable: Boolean = false,
): MediaItem {
    val metadata =
        MediaMetadata
            .Builder()
            .setTitle(title)
            .setIsBrowsable(!playable)
            .setIsPlayable(playable)
            .setMediaType(
                if (playable) MediaMetadata.MEDIA_TYPE_MUSIC else MediaMetadata.MEDIA_TYPE_FOLDER_MIXED,
            ).apply {
                if (!subtitle.isNullOrBlank()) {
                    setSubtitle(subtitle)
                }
            }.build()
    return MediaItem
        .Builder()
        .setMediaId(mediaId)
        .setMediaMetadata(metadata)
        .build()
}

internal fun NativeTrack.toLocalMediaItem(artworkUri: Uri? = null): MediaItem {
    val metadataBuilder =
        MediaMetadata
            .Builder()
            .setTitle(title)
            .setArtist(artists.joinToString(", ").takeIf { it.isNotBlank() })
            .setAlbumTitle(album?.takeIf { it.isNotBlank() })
            .setDurationMs(durationMs.toLong().takeIf { it > 0L })
            .setIsBrowsable(false)
            .setIsPlayable(true)
            .setMediaType(MediaMetadata.MEDIA_TYPE_MUSIC)
            .setExtras(metadataExtras())
    if (artworkUri != null) {
        metadataBuilder.setArtworkUri(artworkUri)
    }

    val builder =
        MediaItem
            .Builder()
            .setMediaId(MediaIds.localTrack(id))
            .setMediaMetadata(metadataBuilder.build())

    val path = localPath?.trim().orEmpty()
    if (path.isNotEmpty()) {
        builder.setUri(Uri.fromFile(File(path)))
    }

    val clipStart = cueStartMs?.toLong()?.takeIf { it > 0L }
    val clipEnd = cueEndMs?.toLong()?.takeIf { it > 0L }
    if (clipStart != null || clipEnd != null) {
        val clip = MediaItem.ClippingConfiguration.Builder()
        if (clipStart != null) {
            clip.setStartPositionMs(clipStart)
        }
        if (clipEnd != null) {
            clip.setEndPositionMs(clipEnd)
        }
        builder.setClippingConfiguration(clip.build())
    }
    return builder.build()
}

private fun NativeTrack.metadataExtras(): Bundle =
    Bundle().apply {
        putBoolean(EXTRA_IS_EXPLICIT, isExplicit)
        isrc?.trim()?.takeIf { it.isNotEmpty() }?.let { putString(EXTRA_ISRC, it) }
        youtubeId?.trim()?.takeIf { it.isNotEmpty() }?.let { putString(EXTRA_YOUTUBE_ID, it) }
        encodeSourceHints(sourceHints)?.let { putString(EXTRA_SOURCE_HINTS, it) }
    }

/** Builds a playable MediaItem: local file when present, otherwise a re-resolvable remote item. */
internal fun NativeTrack.toPlayableMediaItem(artworkUri: Uri? = null): MediaItem? =
    if (!localPath.isNullOrBlank()) {
        toLocalMediaItem(artworkUri)
    } else {
        toRemoteMediaItem(artworkUri = artworkUri, requireYoutubeId = false)
    }

/**
 * Builds a re-resolvable remote MediaItem.
 *
 * YouTube results keep the stable `ytm:<videoId>` id; catalog tracks without a video id use
 * `catalog:<key>` and are resolved through the Rust audio cascade when played.
 * Returns `null` when [requireYoutubeId] is true and the track has no YouTube id.
 */
internal fun NativeTrack.toRemoteMediaItem(
    artworkUri: Uri? = null,
    requireYoutubeId: Boolean = false,
): MediaItem? {
    val videoId = youtubeId?.trim().orEmpty()
    if (requireYoutubeId && videoId.isEmpty()) return null
    val mediaId =
        if (videoId.isNotEmpty()) {
            MediaIds.ytmTrack(videoId)
        } else {
            val key = id.trim().ifEmpty { "${title.trim()}|${artists.joinToString(",").trim()}" }
            if (key.isBlank()) return null
            MediaIds.catalogTrack(key)
        }
    val metadataBuilder =
        MediaMetadata
            .Builder()
            .setTitle(title)
            .setArtist(artists.joinToString(", ").takeIf { it.isNotBlank() })
            .setAlbumTitle(album?.takeIf { it.isNotBlank() })
            .setDurationMs(durationMs.toLong().takeIf { it > 0L })
            .setIsBrowsable(false)
            .setIsPlayable(true)
            .setMediaType(MediaMetadata.MEDIA_TYPE_MUSIC)
            .setExtras(metadataExtras())
    if (artworkUri != null) {
        metadataBuilder.setArtworkUri(artworkUri)
    }
    return MediaItem
        .Builder()
        .setMediaId(mediaId)
        .setMediaMetadata(metadataBuilder.build())
        .build()
}

/** Returns `null` when the search result has no YouTube video id and therefore cannot be resolved. */
internal fun NativeTrack.toYtmMediaItem(artworkUri: Uri? = null): MediaItem? =
    toRemoteMediaItem(artworkUri = artworkUri, requireYoutubeId = true)

internal fun RadioStation.toMediaItem(): MediaItem {
    val subtitle =
        listOf(codec, "$bitrateKbps kbps")
            .filter { it.isNotBlank() && it != "0 kbps" }
            .joinToString(" · ")
    val metadata =
        MediaMetadata
            .Builder()
            .setTitle(name)
            .setArtist(subtitle.takeIf { it.isNotBlank() })
            .setStation(name)
            .setIsBrowsable(false)
            .setIsPlayable(true)
            .setMediaType(MediaMetadata.MEDIA_TYPE_RADIO_STATION)
            .build()
    return MediaItem
        .Builder()
        .setMediaId(MediaIds.radioStation(id))
        .setUri(streamUrl)
        .setMediaMetadata(metadata)
        .build()
}

internal fun MediaItem.asPlayableLeaf(): MediaItem =
    buildUpon()
        .setMediaMetadata(
            mediaMetadata
                .buildUpon()
                .setIsBrowsable(false)
                .setIsPlayable(true)
                .build(),
        ).build()

internal fun MediaItem.titleOrFallback(fallback: String): String =
    mediaMetadata.title?.toString()?.takeIf { it.isNotBlank() } ?: fallback

internal fun NativeTrack.matchesQuery(query: String): Boolean {
    if (query.isBlank()) return false
    if (title.contains(query, ignoreCase = true)) return true
    if (artists.any { it.contains(query, ignoreCase = true) }) return true
    if (album?.contains(query, ignoreCase = true) == true) return true
    return isrc?.equals(query, ignoreCase = true) == true
}

internal fun formatDurationMs(ms: Long): String {
    if (ms <= 0L) return "--:--"
    val totalSeconds = ms / 1000L
    val hours = totalSeconds / 3600L
    val minutes = (totalSeconds % 3600L) / 60L
    val seconds = totalSeconds % 60L
    return if (hours > 0L) {
        String.format(Locale.US, "%d:%02d:%02d", hours, minutes, seconds)
    } else {
        String.format(Locale.US, "%d:%02d", minutes, seconds)
    }
}
