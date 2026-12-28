package dev.thodstein.omnimusic.native

import android.net.Uri
import android.os.Bundle
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import dev.thodstein.omnimusic.core.NativeTrack
import java.io.File
import java.util.Locale

internal const val EXTRA_IS_EXPLICIT = "dev.thodstein.omnimusic.native.extra.IS_EXPLICIT"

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

    fun localTrack(trackId: String): String = LOCAL_PREFIX + trackId

    fun ytmTrack(videoId: String): String = YTM_PREFIX + videoId

    fun radioStation(stationId: String): String = RADIO_PREFIX + stationId

    fun localTrackId(mediaId: String): String? =
        mediaId.takeIf { it.startsWith(LOCAL_PREFIX) }?.removePrefix(LOCAL_PREFIX)

    fun ytmVideoId(mediaId: String): String? = mediaId.takeIf { it.startsWith(YTM_PREFIX) }?.removePrefix(YTM_PREFIX)

    fun radioStationId(mediaId: String): String? =
        mediaId.takeIf { it.startsWith(RADIO_PREFIX) }?.removePrefix(RADIO_PREFIX)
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
            .setExtras(Bundle().apply { putBoolean(EXTRA_IS_EXPLICIT, isExplicit) })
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

/** Returns `null` when the search result has no YouTube video id and therefore cannot be resolved. */
internal fun NativeTrack.toYtmMediaItem(artworkUri: Uri? = null): MediaItem? {
    val videoId = youtubeId?.trim()?.takeIf { it.isNotEmpty() } ?: return null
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
            .setExtras(Bundle().apply { putBoolean(EXTRA_IS_EXPLICIT, isExplicit) })
    if (artworkUri != null) {
        metadataBuilder.setArtworkUri(artworkUri)
    }
    return MediaItem
        .Builder()
        .setMediaId(MediaIds.ytmTrack(videoId))
        .setMediaMetadata(metadataBuilder.build())
        .build()
}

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
