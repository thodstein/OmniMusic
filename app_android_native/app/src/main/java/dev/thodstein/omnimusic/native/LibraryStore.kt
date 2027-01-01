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

    fun mediaItemToTrackRecord(item: MediaItem): TrackRecord {
        val meta = item.mediaMetadata
        return trackRecordFromMediaFields(
            mediaId = item.mediaId,
            title = meta.title?.toString(),
            artist = meta.artist?.toString(),
            album = meta.albumTitle?.toString(),
            durationMs = (meta.durationMs ?: 0L).coerceAtLeast(0L),
            explicit = meta.extras?.getBoolean(EXTRA_IS_EXPLICIT, false) ?: false,
            uri = item.localConfiguration?.uri?.toString(),
            youtubeId = meta.extras?.getString(EXTRA_YOUTUBE_ID),
            isrc = meta.extras?.getString(EXTRA_ISRC),
            sourceHints = sourceHintsFromBundle(meta.extras),
        )
    }

    private fun toStoredItem(item: MediaItem): StoredMediaItem {
        val meta = item.mediaMetadata
        return StoredMediaItem(
            mediaId = item.mediaId,
            title = meta.title?.toString(),
            artist = meta.artist?.toString(),
            album = meta.albumTitle?.toString(),
            durationMs = (meta.durationMs ?: 0L).coerceAtLeast(0L),
            artworkUri = meta.artworkUri?.toString(),
            explicit = meta.extras?.getBoolean(EXTRA_IS_EXPLICIT, false) ?: false,
            clipStartMs = item.clippingConfiguration.startPositionMs,
            clipEndMs = item.clippingConfiguration.endPositionMs,
            uri = item.localConfiguration?.uri?.toString(),
            youtubeId = meta.extras?.getString(EXTRA_YOUTUBE_ID),
            isrc = meta.extras?.getString(EXTRA_ISRC),
            sourceHints = sourceHintsFromBundle(meta.extras),
        )
    }

    private fun fromStoredItem(stored: StoredMediaItem): MediaItem {
        val metadata =
            MediaMetadata
                .Builder()
                .setTitle(stored.title)
                .setArtist(stored.artist)
                .setAlbumTitle(stored.album)
                .setIsBrowsable(false)
                .setIsPlayable(true)
                .setExtras(
                    Bundle().apply {
                        putBoolean(EXTRA_IS_EXPLICIT, stored.explicit)
                        stored.youtubeId?.let { putString(EXTRA_YOUTUBE_ID, it) }
                        stored.isrc?.let { putString(EXTRA_ISRC, it) }
                        encodeSourceHints(stored.sourceHints)?.let { putString(EXTRA_SOURCE_HINTS, it) }
                    },
                )
        if (stored.durationMs > 0L) {
            metadata.setDurationMs(stored.durationMs)
        }
        stored.artworkUri?.let { metadata.setArtworkUri(Uri.parse(it)) }
        val builder =
            MediaItem
                .Builder()
                .setMediaId(stored.mediaId)
                .setMediaMetadata(metadata.build())
        stored.uri?.let { builder.setUri(Uri.parse(it)) }
        if (stored.clipStartMs > 0L || stored.clipEndMs > 0L) {
            val clip = MediaItem.ClippingConfiguration.Builder()
            if (stored.clipStartMs > 0L) clip.setStartPositionMs(stored.clipStartMs)
            if (stored.clipEndMs > 0L) clip.setEndPositionMs(stored.clipEndMs)
            builder.setClippingConfiguration(clip.build())
        }
        return builder.build()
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

    private fun encodeItems(items: Collection<MediaItem>): String =
        LibraryItemCodec.encodeItems(items.map { toStoredItem(it) })

    private fun decodeItems(raw: String?): List<MediaItem> =
        LibraryItemCodec.decodeItems(raw).map { fromStoredItem(it) }
}
