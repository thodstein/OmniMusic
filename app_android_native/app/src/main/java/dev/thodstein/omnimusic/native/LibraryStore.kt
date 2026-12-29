package dev.thodstein.omnimusic.native

import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import android.os.Bundle
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import dev.thodstein.omnimusic.core.NativeScanReport
import dev.thodstein.omnimusic.core.NativeTrack
import org.json.JSONArray
import org.json.JSONObject

/**
 * Process-wide library state shared by [MainActivity] and [PlaybackService].
 *
 * The last [NativeScanReport] lives in memory (the Rust core produces it on demand), while
 * favorites, recent items and disliked items are persisted as JSON in private SharedPreferences.
 * No stream URLs or VPN secrets are stored here beyond what Media3 needs to replay a radio
 * station that is part of the public catalog.
 */
internal object LibraryStore {
    private const val PREFS_NAME = "omnimusic_native_library"
    private const val KEY_FAVORITES = "favorites_v1"
    private const val KEY_RECENT = "recent_v1"
    private const val KEY_DISLIKED = "disliked_v1"
    private const val MAX_RECENT = 50

    private val lock = Any()
    private var prefs: SharedPreferences? = null
    private var database: OmniDatabase? = null
    private var scanReport: NativeScanReport? = null
    private val localTracks = HashMap<String, NativeTrack>()
    private val favorites = LinkedHashMap<String, MediaItem>()
    private val recent = ArrayList<MediaItem>()
    private val disliked = LinkedHashSet<String>()

    fun init(context: Context) {
        synchronized(lock) {
            if (database != null) return
            val appContext = context.applicationContext
            val p = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            prefs = p
            val db = OmniDatabase.get(appContext)
            database = db
            // One-time migration of legacy SharedPreferences JSON into shared schema `settings`.
            val favoritesRaw =
                db.getSetting(KEY_FAVORITES) ?: p.getString(KEY_FAVORITES, null)?.also {
                    db.putSetting(KEY_FAVORITES, it)
                }
            val recentRaw =
                db.getSetting(KEY_RECENT) ?: p.getString(KEY_RECENT, null)?.also {
                    db.putSetting(KEY_RECENT, it)
                }
            val dislikedRaw =
                db.getSetting(KEY_DISLIKED) ?: p.getStringSet(KEY_DISLIKED, null)?.let { set ->
                    JSONArray(set.toList()).toString().also { db.putSetting(KEY_DISLIKED, it) }
                }
            favorites.clear()
            decodeItems(favoritesRaw).forEach { favorites[it.mediaId] = it }
            recent.clear()
            recent.addAll(decodeItems(recentRaw).take(MAX_RECENT))
            disliked.clear()
            if (dislikedRaw != null) {
                try {
                    val array = JSONArray(dislikedRaw)
                    for (i in 0 until array.length()) {
                        array.optString(i).takeIf { it.isNotBlank() }?.let { disliked.add(it) }
                    }
                } catch (_: Exception) {
                    // ignore malformed legacy data
                }
            }
            p.edit().clear().apply()
            if (db.canonicalFavoriteIds().isEmpty() && favorites.isNotEmpty()) {
                favorites.values.forEach { item ->
                    runCatching { db.setFavorite(mediaItemToTrackRecord(item), true) }
                }
            }
        }
    }

    /** Re-reads persisted favorites/recent settings after a sync pull applied remote documents. */
    fun reloadFromStorage() {
        synchronized(lock) {
            val db = database ?: return
            val favoritesRaw = db.getSetting(KEY_FAVORITES)
            favorites.clear()
            decodeItems(favoritesRaw).forEach { favorites[it.mediaId] = it }
            val recentRaw = db.getSetting(KEY_RECENT)
            recent.clear()
            recent.addAll(decodeItems(recentRaw).take(MAX_RECENT))
        }
    }

    fun setScanReport(report: NativeScanReport) {
        synchronized(lock) {
            scanReport = report
            localTracks.clear()
            report.tracks.forEach { localTracks[it.id] = it }
        }
    }

    fun scanReport(): NativeScanReport? = synchronized(lock) { scanReport }

    fun localTracks(): List<NativeTrack> = synchronized(lock) { scanReport?.tracks.orEmpty() }

    fun localTrack(id: String): NativeTrack? = synchronized(lock) { localTracks[id] }

    fun isFavorite(mediaId: String): Boolean = synchronized(lock) { favorites.containsKey(mediaId) }

    fun isDisliked(mediaId: String): Boolean = synchronized(lock) { disliked.contains(mediaId) }

    fun favorites(): List<MediaItem> = synchronized(lock) { favorites.values.toList() }

    fun recent(): List<MediaItem> = synchronized(lock) { recent.toList() }

    /** Toggles the favorite state of [item] and returns the new state. */
    fun toggleFavorite(item: MediaItem): Boolean {
        val mediaId = item.mediaId
        if (mediaId.isEmpty()) return false
        synchronized(lock) {
            if (favorites.remove(mediaId) != null) {
                persistLocked()
                runCatching { database?.setFavorite(mediaItemToTrackRecord(item), false) }
                return false
            }
            favorites[mediaId] = item
            disliked.remove(mediaId)
            persistLocked()
            runCatching { database?.setFavorite(mediaItemToTrackRecord(item), true) }
            return true
        }
    }

    fun setDisliked(
        item: MediaItem,
        dislikedNow: Boolean,
    ) {
        val mediaId = item.mediaId
        if (mediaId.isEmpty()) return
        synchronized(lock) {
            if (dislikedNow) {
                disliked.add(mediaId)
                if (favorites.remove(mediaId) != null) {
                    runCatching { database?.setFavorite(mediaItemToTrackRecord(item), false) }
                }
            } else {
                disliked.remove(mediaId)
            }
            persistLocked()
        }
    }

    private fun mediaItemToTrackRecord(item: MediaItem): TrackRecord {
        val meta = item.mediaMetadata
        val artists =
            meta.artist
                ?.toString()
                .orEmpty()
                .split(",")
                .map { it.trim() }
                .filter { it.isNotEmpty() }
        val localPath =
            item.localConfiguration
                ?.uri
                ?.path
                ?.takeIf { it.startsWith("/") }
        val sourceHints =
            MediaIds.ytmVideoId(item.mediaId)?.let { mapOf("youtube" to it) }.orEmpty()
        return TrackRecord(
            id = item.mediaId,
            title =
                meta.title
                    ?.toString()
                    ?.trim()
                    .orEmpty()
                    .ifEmpty { item.mediaId },
            artists = artists,
            album =
                meta.albumTitle
                    ?.toString()
                    ?.trim()
                    ?.takeIf { it.isNotEmpty() },
            durationMs = (meta.durationMs ?: 0L).coerceAtLeast(0L),
            isExplicit = meta.extras?.getBoolean(EXTRA_IS_EXPLICIT, false) ?: false,
            localPath = localPath,
            sourceHints = sourceHints,
        )
    }

    fun addRecent(item: MediaItem) {
        val mediaId = item.mediaId
        if (mediaId.isEmpty() || mediaId == MediaIds.ROOT) return
        synchronized(lock) {
            recent.removeAll { it.mediaId == mediaId }
            recent.add(0, item)
            while (recent.size > MAX_RECENT) {
                recent.removeAt(recent.size - 1)
            }
            persistLocked()
            try {
                database?.recordPlayback(item)
            } catch (_: Exception) {
                // playback logging must never break playback
            }
        }
    }

    private fun persistLocked() {
        val db = database ?: return
        db.putSetting(KEY_FAVORITES, encodeItems(favorites.values))
        db.putSetting(KEY_RECENT, encodeItems(recent))
        db.putSetting(KEY_DISLIKED, JSONArray(LinkedHashSet(disliked)).toString())
    }

    private fun encodeItems(items: Collection<MediaItem>): String {
        val array = JSONArray()
        for (item in items) {
            array.put(encodeItem(item))
        }
        return array.toString()
    }

    private fun encodeItem(item: MediaItem): JSONObject {
        val meta = item.mediaMetadata
        val obj = JSONObject()
        obj.put("mediaId", item.mediaId)
        meta.title?.let { obj.put("title", it.toString()) }
        meta.artist?.let { obj.put("artist", it.toString()) }
        meta.albumTitle?.let { obj.put("album", it.toString()) }
        if (meta.durationMs != null && meta.durationMs!! > 0L) {
            obj.put("durationMs", meta.durationMs!!)
        }
        meta.artworkUri?.let { obj.put("artworkUri", it.toString()) }
        item.localConfiguration?.uri?.let { obj.put("uri", it.toString()) }
        obj.put("explicit", meta.extras?.getBoolean(EXTRA_IS_EXPLICIT, false) ?: false)
        val clip = item.clippingConfiguration
        if (clip.startPositionMs > 0L) {
            obj.put("clipStartMs", clip.startPositionMs)
        }
        if (clip.endPositionMs > 0L) {
            obj.put("clipEndMs", clip.endPositionMs)
        }
        return obj
    }

    private fun decodeItems(raw: String?): List<MediaItem> {
        if (raw.isNullOrBlank()) return emptyList()
        return try {
            val array = JSONArray(raw)
            val out = ArrayList<MediaItem>(array.length())
            for (i in 0 until array.length()) {
                val obj = array.optJSONObject(i) ?: continue
                decodeItem(obj)?.let { out.add(it) }
            }
            out
        } catch (_: Exception) {
            emptyList()
        }
    }

    private fun decodeItem(obj: JSONObject): MediaItem? {
        val mediaId = obj.optString("mediaId").takeIf { it.isNotBlank() && it != "null" } ?: return null
        val metadata =
            MediaMetadata
                .Builder()
                .setTitle(obj.optStringOrNull("title"))
                .setArtist(obj.optStringOrNull("artist"))
                .setAlbumTitle(obj.optStringOrNull("album"))
                .setIsBrowsable(false)
                .setIsPlayable(true)
                .setExtras(Bundle().apply { putBoolean(EXTRA_IS_EXPLICIT, obj.optBoolean("explicit", false)) })
        val duration = obj.optLong("durationMs", 0L)
        if (duration > 0L) {
            metadata.setDurationMs(duration)
        }
        obj.optStringOrNull("artworkUri")?.let { metadata.setArtworkUri(Uri.parse(it)) }

        val builder =
            MediaItem
                .Builder()
                .setMediaId(mediaId)
                .setMediaMetadata(metadata.build())
        obj.optStringOrNull("uri")?.let { builder.setUri(Uri.parse(it)) }

        val clipStart = obj.optLong("clipStartMs", 0L)
        val clipEnd = obj.optLong("clipEndMs", 0L)
        if (clipStart > 0L || clipEnd > 0L) {
            val clip = MediaItem.ClippingConfiguration.Builder()
            if (clipStart > 0L) clip.setStartPositionMs(clipStart)
            if (clipEnd > 0L) clip.setEndPositionMs(clipEnd)
            builder.setClippingConfiguration(clip.build())
        }
        return builder.build()
    }

    private fun JSONObject.optStringOrNull(key: String): String? =
        optString(key).takeIf { it.isNotBlank() && it != "null" }
}
