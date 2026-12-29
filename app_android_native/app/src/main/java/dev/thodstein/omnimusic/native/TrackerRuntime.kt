package dev.thodstein.omnimusic.native

import android.content.Context
import android.content.SharedPreferences
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean

/** Pure scrobbling rules shared by the native playback service and JVM tests. */
internal object ScrobblePolicy {
    const val MIN_DURATION_MS = 30_000L
    const val UNKNOWN_LENGTH_THRESHOLD_MS = 240_000L

    fun isEligible(
        playedMs: Long,
        durationMs: Long,
        completed: Boolean = false,
    ): Boolean {
        if (durationMs > 0L) {
            if (durationMs <= MIN_DURATION_MS) return false
            if (completed) return true
            return playedMs * 2 >= durationMs
        }
        return completed || playedMs >= UNKNOWN_LENGTH_THRESHOLD_MS
    }

    fun isScrobbleableMediaId(mediaId: String): Boolean {
        val id = mediaId.lowercase()
        return !(id.startsWith("radio:") || id.startsWith("podcast:") || id.startsWith("local-radio:"))
    }

    fun retryDelayMs(attempts: Int): Long {
        val exponent = attempts.coerceIn(0, 5)
        return (60_000L shl exponent).coerceIn(30_000L, 1_800_000L)
    }
}

internal data class TrackerPrefs(
    val scrobbleEnabled: Boolean = true,
    val lastfmEnabled: Boolean = false,
    val listenbrainzEnabled: Boolean = false,
) {
    companion object {
        private const val PREFS = "omnimusic_tracker_prefs"
        private const val KEY_SCROBBLE = "scrobble_enabled"
        private const val KEY_LASTFM = "lastfm_enabled"
        private const val KEY_LISTENBRAINZ = "listenbrainz_enabled"

        fun prefs(context: Context): SharedPreferences =
            context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

        fun load(context: Context): TrackerPrefs {
            val p = prefs(context)
            return TrackerPrefs(
                scrobbleEnabled = p.getBoolean(KEY_SCROBBLE, true),
                lastfmEnabled = p.getBoolean(KEY_LASTFM, false),
                listenbrainzEnabled = p.getBoolean(KEY_LISTENBRAINZ, false),
            )
        }

        fun save(
            context: Context,
            value: TrackerPrefs,
        ) {
            prefs(context)
                .edit()
                .putBoolean(KEY_SCROBBLE, value.scrobbleEnabled)
                .putBoolean(KEY_LASTFM, value.lastfmEnabled)
                .putBoolean(KEY_LISTENBRAINZ, value.listenbrainzEnabled)
                .apply()
        }
    }
}

internal object TrackerSecrets {
    const val LASTFM_API_KEY = "trackers.lastfm.api_key"
    const val LASTFM_API_SECRET = "trackers.lastfm.api_secret"
    const val LASTFM_SESSION_KEY = "trackers.lastfm.session_key"
    const val LASTFM_USERNAME = "trackers.lastfm.username"
    const val LISTENBRAINZ_TOKEN = "trackers.listenbrainz.token"
    const val LISTENBRAINZ_USER = "trackers.listenbrainz.username"
}

/**
 * Native scrobbling runtime: sends now-playing/scrobbles through [OmniCore] and persists failures
 * into the shared `offline_action_queue` table for retry. Credentials live only in
 * [SecureSecretStore].
 */
internal class NativeScrobbleTracker(
    context: Context,
    private val core: OmniCore,
    private val scope: CoroutineScope,
) {
    private val appContext = context.applicationContext
    private val db = OmniDatabase.get(appContext)
    private val flushing = AtomicBoolean(false)

    private var currentItem: MediaItem? = null
    private var startedAtMs: Long = 0L
    private var playedMs: Long = 0L
    private var playingSinceMs: Long? = null
    private var lastTitle: String = ""
    private var lastArtist: String = ""
    private var lastAlbum: String? = null
    private var lastDurationMs: Long = 0L

    fun onMediaItemTransition(
        mediaItem: MediaItem?,
        playing: Boolean,
    ) {
        val previous = currentItem
        if (previous != null) {
            accumulate()
            finalize(previous, completed = false)
        }
        currentItem = mediaItem
        startedAtMs = System.currentTimeMillis()
        playedMs = 0L
        playingSinceMs = if (playing) System.currentTimeMillis() else null
        if (mediaItem != null) sendNowPlaying(mediaItem)
    }

    fun onIsPlayingChanged(isPlaying: Boolean) {
        if (isPlaying) {
            if (playingSinceMs == null) playingSinceMs = System.currentTimeMillis()
        } else {
            accumulate()
            playingSinceMs = null
        }
    }

    fun onPlaybackStateChanged(state: Int) {
        if (state == Player.STATE_ENDED) {
            accumulate()
            currentItem?.let { finalize(it, completed = true) }
            currentItem = null
            playingSinceMs = null
            playedMs = 0L
        }
    }

    fun flushQueue() {
        if (!flushing.compareAndSet(false, true)) return
        scope.launch(Dispatchers.IO) {
            try {
                val rows = db.pendingOfflineActions(50)
                for (row in rows) {
                    val id = row.optLong("id")
                    val action = row.optString("action_type")
                    val attempts = row.optInt("attempts", 0)
                    val payload = runCatching { JSONObject(row.optString("payload_json")) }.getOrNull()
                    if (payload == null) {
                        db.markOfflineAction(id, "failed", "bad payload", 0L)
                        continue
                    }
                    val artist = payload.optString("artist")
                    val title = payload.optString("title")
                    val album = payload.optString("album").ifBlank { null }
                    val timestamp = payload.optLong("timestamp")
                    val durationMs = payload.optLong("duration_ms").coerceAtLeast(0L).toULong()
                    val result =
                        when (action) {
                            "scrobble.lastfm" -> {
                                val apiKey = SecureSecretStore.get(appContext, TrackerSecrets.LASTFM_API_KEY)
                                val secret = SecureSecretStore.get(appContext, TrackerSecrets.LASTFM_API_SECRET)
                                val session = SecureSecretStore.get(appContext, TrackerSecrets.LASTFM_SESSION_KEY)
                                if (apiKey.isNullOrBlank() || secret.isNullOrBlank() || session.isNullOrBlank()) {
                                    Result.failure(OmniCoreException("Last.fm не настроен"))
                                } else {
                                    core.lastfmScrobble(
                                        apiKey,
                                        secret,
                                        session,
                                        artist,
                                        title,
                                        album,
                                        timestamp,
                                        durationMs,
                                    )
                                }
                            }
                            "scrobble.listenbrainz" -> {
                                val token = SecureSecretStore.get(appContext, TrackerSecrets.LISTENBRAINZ_TOKEN)
                                if (token.isNullOrBlank()) {
                                    Result.failure(OmniCoreException("ListenBrainz не настроен"))
                                } else {
                                    core.listenbrainzScrobble(token, artist, title, album, timestamp, durationMs)
                                }
                            }
                            else -> continue
                        }
                    if (result.isSuccess) {
                        db.markOfflineAction(id, "done", null, 0L)
                    } else {
                        db.markOfflineAction(
                            id,
                            "pending",
                            result.exceptionOrNull()?.message?.take(300),
                            System.currentTimeMillis() + ScrobblePolicy.retryDelayMs(attempts),
                        )
                    }
                }
            } finally {
                flushing.set(false)
            }
        }
    }

    private fun accumulate() {
        val since = playingSinceMs ?: return
        val now = System.currentTimeMillis()
        if (now > since) playedMs += now - since
        playingSinceMs = now
    }

    private fun sendNowPlaying(item: MediaItem) {
        val prefs = TrackerPrefs.load(appContext)
        if (!prefs.scrobbleEnabled) return
        if (!ScrobblePolicy.isScrobbleableMediaId(item.mediaId)) return
        val meta = item.mediaMetadata
        val title =
            meta.title
                ?.toString()
                ?.trim()
                .orEmpty()
        val artist =
            meta.artist
                ?.toString()
                ?.trim()
                .orEmpty()
        if (title.isBlank() || artist.isBlank()) return
        val album =
            meta.albumTitle
                ?.toString()
                ?.trim()
                ?.ifBlank { null }
        val durationMs = (meta.durationMs ?: 0L).coerceAtLeast(0L)
        if (durationMs in 1..ScrobblePolicy.MIN_DURATION_MS) return
        lastTitle = title
        lastArtist = artist
        lastAlbum = album
        lastDurationMs = durationMs
        scope.launch(Dispatchers.IO) {
            if (prefs.lastfmEnabled) {
                val apiKey = SecureSecretStore.get(appContext, TrackerSecrets.LASTFM_API_KEY) ?: return@launch
                val secret = SecureSecretStore.get(appContext, TrackerSecrets.LASTFM_API_SECRET) ?: return@launch
                val session = SecureSecretStore.get(appContext, TrackerSecrets.LASTFM_SESSION_KEY) ?: return@launch
                runCatching {
                    core.lastfmNowPlaying(apiKey, secret, session, artist, title, album, durationMs.toULong())
                }
            }
            if (prefs.listenbrainzEnabled) {
                val token = SecureSecretStore.get(appContext, TrackerSecrets.LISTENBRAINZ_TOKEN) ?: return@launch
                runCatching {
                    core.listenbrainzPlayingNow(token, artist, title, album, durationMs.toULong())
                }
            }
        }
        flushQueue()
    }

    private fun finalize(
        item: MediaItem,
        completed: Boolean,
    ) {
        val prefs = TrackerPrefs.load(appContext)
        if (!prefs.scrobbleEnabled) return
        if (!ScrobblePolicy.isScrobbleableMediaId(item.mediaId)) return
        val meta = item.mediaMetadata
        val title =
            meta.title
                ?.toString()
                ?.trim()
                .orEmpty()
        val artist =
            meta.artist
                ?.toString()
                ?.trim()
                .orEmpty()
        if (title.isBlank() || artist.isBlank()) return
        val album =
            meta.albumTitle
                ?.toString()
                ?.trim()
                ?.ifBlank { null }
        val durationMs = (meta.durationMs ?: lastDurationMs).coerceAtLeast(0L)
        if (!ScrobblePolicy.isEligible(playedMs, durationMs, completed)) return
        val timestamp = (startedAtMs / 1000L).coerceAtLeast(0L)
        val playedSnapshot = playedMs
        scope.launch(Dispatchers.IO) {
            if (prefs.lastfmEnabled) {
                val apiKey = SecureSecretStore.get(appContext, TrackerSecrets.LASTFM_API_KEY)
                val secret = SecureSecretStore.get(appContext, TrackerSecrets.LASTFM_API_SECRET)
                val session = SecureSecretStore.get(appContext, TrackerSecrets.LASTFM_SESSION_KEY)
                if (!apiKey.isNullOrBlank() && !secret.isNullOrBlank() && !session.isNullOrBlank()) {
                    val result =
                        core.lastfmScrobble(
                            apiKey,
                            secret,
                            session,
                            artist,
                            title,
                            album,
                            timestamp,
                            durationMs.toULong(),
                        )
                    if (result.isFailure) {
                        db.enqueueOfflineAction(
                            "scrobble.lastfm",
                            JSONObject()
                                .put("artist", artist)
                                .put("title", title)
                                .put("album", album ?: JSONObject.NULL)
                                .put("timestamp", timestamp)
                                .put("duration_ms", durationMs)
                                .put("played_ms", playedSnapshot)
                                .toString(),
                        )
                    }
                }
            }
            if (prefs.listenbrainzEnabled) {
                val token = SecureSecretStore.get(appContext, TrackerSecrets.LISTENBRAINZ_TOKEN)
                if (!token.isNullOrBlank()) {
                    val result = core.listenbrainzScrobble(token, artist, title, album, timestamp, durationMs.toULong())
                    if (result.isFailure) {
                        db.enqueueOfflineAction(
                            "scrobble.listenbrainz",
                            JSONObject()
                                .put("artist", artist)
                                .put("title", title)
                                .put("album", album ?: JSONObject.NULL)
                                .put("timestamp", timestamp)
                                .put("duration_ms", durationMs)
                                .put("played_ms", playedSnapshot)
                                .toString(),
                        )
                    }
                }
            }
        }
    }
}
