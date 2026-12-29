package dev.thodstein.omnimusic.native

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.media.AudioManager
import android.media.audiofx.Equalizer
import android.media.audiofx.LoudnessEnhancer
import android.net.Uri
import android.os.Bundle
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.CommandButton
import androidx.media3.session.LibraryResult
import androidx.media3.session.MediaLibraryService
import androidx.media3.session.MediaLibraryService.LibraryParams
import androidx.media3.session.MediaLibraryService.MediaLibrarySession
import androidx.media3.session.MediaSession
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionResult
import com.google.common.collect.ImmutableList
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.SettableFuture
import dev.thodstein.omnimusic.core.NativeTrack
import dev.thodstein.omnimusic.nativeclient.R
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * Media3 [MediaLibraryService] backing the native OmniMusic client.
 *
 * - Playback uses [ExoPlayer] with a Media3 [MediaLibrarySession].
 * - The Browse Tree exposes exactly four stable roots: `wave`, `library`, `radio`,
 *   `smart_playlists`; every list is served in pages (max 50 items).
 * - Search is executed through [OmniCore.searchYtm]; legacy `playFromSearch` requests arrive as
 *   MediaItems with [MediaItem.RequestMetadata.searchQuery] and are resolved through
 *   [OmniCore.resolveYtm] before ExoPlayer plays the first result (Media3 1.11 removed the
 *   dedicated `onPlayFromSearch` callback).
 * - Custom commands: like/dislike, wave-from-track, -15s, +30s, Smart Replace.
 */
@OptIn(UnstableApi::class)
class PlaybackService : MediaLibraryService() {
    private lateinit var player: ExoPlayer
    private lateinit var core: OmniCore
    private lateinit var prefs: SharedPreferences
    private lateinit var scrobbleTracker: NativeScrobbleTracker
    private var mediaSession: MediaLibrarySession? = null
    private val scope = CoroutineScope(SupervisorJob())

    @Volatile
    private var radioCache: List<RadioStation>? = null

    private var equalizer: Equalizer? = null
    private var loudnessEnhancer: LoudnessEnhancer? = null

    private val searchCache = ConcurrentHashMap<String, List<MediaItem>>()

    override fun onCreate() {
        super.onCreate()
        core = OmniCore.get(this)
        LibraryStore.init(this)
        prefs = getSharedPreferences(PREFS_NAME, MODE_PRIVATE)
        instance = this
        scrobbleTracker = NativeScrobbleTracker(this, core, scope)

        // Register libsingbox.so with the Rust VPN engine off the main thread.
        scope.launch { core.ensureVpnInitialized() }
        scrobbleTracker.flushQueue()

        val httpDataSourceFactory =
            DefaultHttpDataSource
                .Factory()
                .setUserAgent(USER_AGENT)
                .setAllowCrossProtocolRedirects(true)
                .setConnectTimeoutMs(15_000)
                .setReadTimeoutMs(30_000)
        val mediaSourceFactory = DefaultMediaSourceFactory(httpDataSourceFactory)
        val audioSessionId =
            (getSystemService(Context.AUDIO_SERVICE) as? AudioManager)?.generateAudioSessionId() ?: 0

        player =
            ExoPlayer
                .Builder(this)
                .setMediaSourceFactory(mediaSourceFactory)
                .setAudioAttributes(
                    AudioAttributes
                        .Builder()
                        .setUsage(C.USAGE_MEDIA)
                        .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                        .build(),
                    // handleAudioFocus =
                    true,
                ).setWakeMode(C.WAKE_MODE_NETWORK)
                .setHandleAudioBecomingNoisy(true)
                .build()
        if (audioSessionId > 0) {
            runCatching { player.setAudioSessionId(audioSessionId) }
        }

        // Apply the persisted DSP config (Rust dsp_default_config_json base + user EQ bands).
        scope.launch {
            val saved =
                withContext(Dispatchers.IO) {
                    runCatching { OmniDatabase.get(applicationContext).getSetting(SETTING_DSP_CONFIG) }.getOrNull()
                }
            withContext(Dispatchers.Main.immediate) {
                applyEqualizer(EqDefaults.parseConfig(saved))
            }
        }

        player.addListener(
            object : Player.Listener {
                override fun onMediaItemTransition(
                    mediaItem: MediaItem?,
                    reason: Int,
                ) {
                    scrobbleTracker.onMediaItemTransition(mediaItem, player.isPlaying)
                    if (mediaItem != null) {
                        LibraryStore.addRecent(mediaItem)
                        persistPlaybackState(mediaItem, 0L)
                        grantArtworkToControllers(mediaItem)
                    }
                    refreshCustomButtons()
                }

                override fun onIsPlayingChanged(isPlaying: Boolean) {
                    scrobbleTracker.onIsPlayingChanged(isPlaying)
                    if (!isPlaying) persistCurrentState()
                }

                override fun onPlaybackStateChanged(playbackState: Int) {
                    scrobbleTracker.onPlaybackStateChanged(playbackState)
                    if (playbackState == Player.STATE_ENDED) persistCurrentState()
                }
            },
        )

        mediaSession =
            MediaLibrarySession
                .Builder(this, player, PlaybackCallback())
                .setSessionActivity(sessionActivity())
                .setCustomLayout(buildButtons(liked = false, disliked = false))
                .setMediaButtonPreferences(buildButtons(liked = false, disliked = false))
                .build()
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaLibrarySession? = mediaSession

    fun flushTrackers() {
        if (::scrobbleTracker.isInitialized) scrobbleTracker.flushQueue()
    }

    override fun onDestroy() {
        scope.cancel()
        if (::player.isInitialized) {
            persistCurrentState()
        }
        if (instance === this) instance = null
        releaseEqualizer()
        mediaSession?.release()
        mediaSession = null
        if (::player.isInitialized) {
            player.release()
        }
        super.onDestroy()
    }

    private fun releaseEqualizer() {
        runCatching { equalizer?.release() }
        equalizer = null
        runCatching { loudnessEnhancer?.release() }
        loudnessEnhancer = null
    }

    /** Configures Android's built-in Equalizer + LoudnessEnhancer on the ExoPlayer session (GMS-free). */
    private fun applyEqualizer(settings: EqSettings) {
        releaseEqualizer()
        if (!::player.isInitialized) return
        val sessionId = player.audioSessionId.takeIf { it > 0 } ?: return
        val eq = runCatching { Equalizer(0, sessionId) }.getOrNull() ?: return
        var attached = false
        try {
            val bandCount = eq.numberOfBands.toInt()
            if (bandCount > 0) {
                val deviceFreqs = (0 until bandCount).map { eq.getCenterFreq(it.toShort()) / 1000f }
                val mapped = EqDefaults.mapToDeviceBands(settings.bandsDb, deviceFreqs)
                val range = eq.bandLevelRange
                val minMb = if (range.size >= 2) range[0].toInt() else -1500
                val maxMb = if (range.size >= 2) range[1].toInt() else 1500
                for (index in 0 until bandCount) {
                    val gainDb = mapped.getOrElse(index) { 0f }
                    val millibels = (gainDb * 100f).roundToInt().coerceIn(minMb, maxMb)
                    eq.setBandLevel(index.toShort(), millibels.toShort())
                }
                eq.enabled = EqDefaults.isActive(settings)
                equalizer = eq
                attached = true
            }
        } catch (_: Exception) {
            // Device equalizer may be unavailable while another effect holds the session.
        }
        if (!attached) {
            runCatching { eq.release() }
            return
        }
        val loud = runCatching { LoudnessEnhancer(sessionId) }.getOrNull()
        if (loud != null) {
            runCatching {
                loud.setTargetGain((settings.preampDb * 100f).roundToInt())
                loud.enabled = abs(settings.preampDb) > 0.05f
                loudnessEnhancer = loud
            }.onFailure { runCatching { loud.release() } }
        }
    }

    private fun sessionActivity(): PendingIntent {
        val intent =
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
        return PendingIntent.getActivity(
            this,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    // ---------------------------------------------------------------------------------------------
    // Media button preferences / custom commands
    // ---------------------------------------------------------------------------------------------

    private fun customCommand(action: String): SessionCommand = SessionCommand(action, Bundle.EMPTY)

    private fun buildButtons(
        liked: Boolean,
        disliked: Boolean,
    ): List<CommandButton> =
        listOf(
            CommandButton
                .Builder(
                    if (liked) CommandButton.ICON_THUMB_UP_FILLED else CommandButton.ICON_THUMB_UP_UNFILLED,
                ).setSessionCommand(customCommand(ACTION_LIKE))
                .setDisplayName(getString(R.string.action_like))
                .setSlots(CommandButton.SLOT_OVERFLOW)
                .build(),
            CommandButton
                .Builder(
                    if (disliked) CommandButton.ICON_THUMB_DOWN_FILLED else CommandButton.ICON_THUMB_DOWN_UNFILLED,
                ).setSessionCommand(customCommand(ACTION_DISLIKE))
                .setDisplayName(getString(R.string.action_dislike))
                .setSlots(CommandButton.SLOT_OVERFLOW)
                .build(),
            CommandButton
                .Builder(CommandButton.ICON_SHUFFLE_STAR)
                .setSessionCommand(customCommand(ACTION_WAVE_FROM_TRACK))
                .setDisplayName(getString(R.string.action_wave_from_track))
                .setSlots(CommandButton.SLOT_OVERFLOW)
                .build(),
            CommandButton
                .Builder(CommandButton.ICON_SKIP_BACK_15)
                .setSessionCommand(customCommand(ACTION_REWIND_15))
                .setDisplayName(getString(R.string.action_rewind_15))
                .setSlots(CommandButton.SLOT_BACK_SECONDARY, CommandButton.SLOT_OVERFLOW)
                .build(),
            CommandButton
                .Builder(CommandButton.ICON_SKIP_FORWARD_30)
                .setSessionCommand(customCommand(ACTION_FORWARD_30))
                .setDisplayName(getString(R.string.action_forward_30))
                .setSlots(CommandButton.SLOT_FORWARD_SECONDARY, CommandButton.SLOT_OVERFLOW)
                .build(),
            CommandButton
                .Builder(CommandButton.ICON_SYNC)
                .setSessionCommand(customCommand(ACTION_SMART_REPLACE))
                .setDisplayName(getString(R.string.action_smart_replace))
                .setSlots(CommandButton.SLOT_OVERFLOW)
                .build(),
        )

    private fun refreshCustomButtons() {
        val session = mediaSession ?: return
        val item = player.currentMediaItem
        val liked = item != null && LibraryStore.isFavorite(item.mediaId)
        val disliked = item != null && LibraryStore.isDisliked(item.mediaId)
        val buttons = buildButtons(liked, disliked)
        session.setCustomLayout(buttons)
        session.setMediaButtonPreferences(buttons)
    }

    private fun handleRating(like: Boolean): SessionResult {
        val item =
            player.currentMediaItem
                ?: return SessionResult(SessionResult.RESULT_ERROR_INVALID_STATE)
        if (like) {
            val nowFavorite = LibraryStore.toggleFavorite(item)
            if (nowFavorite) {
                LibraryStore.setDisliked(item, false)
            }
        } else {
            val nowDisliked = !LibraryStore.isDisliked(item.mediaId)
            LibraryStore.setDisliked(item, nowDisliked)
        }
        refreshCustomButtons()
        return SessionResult(SessionResult.RESULT_SUCCESS)
    }

    private fun seekBy(deltaMs: Long): SessionResult {
        if (player.currentMediaItem == null) {
            return SessionResult(SessionResult.RESULT_ERROR_INVALID_STATE)
        }
        val current = player.currentPosition.coerceAtLeast(0L)
        var target = (current + deltaMs).coerceAtLeast(0L)
        val duration = player.duration
        if (deltaMs > 0L && duration != C.TIME_UNSET && duration > 0L) {
            target = target.coerceAtMost(duration)
        }
        player.seekTo(target)
        return SessionResult(SessionResult.RESULT_SUCCESS)
    }

    // ---------------------------------------------------------------------------------------------
    // Coroutine helpers
    // ---------------------------------------------------------------------------------------------

    private fun <T> future(block: suspend () -> T): ListenableFuture<T> {
        val result = SettableFuture.create<T>()
        scope.launch(Dispatchers.IO) {
            try {
                result.set(block())
            } catch (e: CancellationException) {
                result.setException(e)
            } catch (t: Throwable) {
                result.setException(t)
            }
        }
        return result
    }

    private suspend fun <T> onPlayerThread(block: () -> T): T = withContext(Dispatchers.Main.immediate) { block() }

    // ---------------------------------------------------------------------------------------------
    // Playback resolution
    // ---------------------------------------------------------------------------------------------

    private suspend fun resolveRequest(item: MediaItem): List<MediaItem> {
        val searchQuery = item.requestMetadata.searchQuery?.trim()
        if (searchQuery != null &&
            item.localConfiguration == null &&
            (item.mediaId.isEmpty() || item.mediaId.startsWith("search:"))
        ) {
            return resolveSearchRequest(searchQuery)
        }

        val mediaId = item.mediaId
        if (mediaId.isEmpty()) {
            return if (item.localConfiguration != null) listOf(item) else emptyList()
        }
        return when {
            mediaId == MediaIds.WAVE_QUICK || mediaId.startsWith("wave:preset:") ->
                waveQueue(mediaId)
            mediaId.startsWith("local:") ->
                if (item.localConfiguration != null) listOf(item) else listOfNotNull(resolveToPlayable(item))
            mediaId.startsWith("ytm:") ->
                listOfNotNull(resolveToPlayable(item))
            mediaId.startsWith("radio:") -> {
                val stationId = MediaIds.radioStationId(mediaId)
                val station = radioStations().firstOrNull { it.id == stationId }
                when {
                    station != null -> listOf(station.toMediaItem())
                    item.localConfiguration != null -> listOf(item)
                    else -> emptyList()
                }
            }
            else -> if (item.localConfiguration != null) listOf(item) else listOfNotNull(resolveToPlayable(item))
        }
    }

    private suspend fun resolveQueue(items: List<MediaItem>): List<MediaItem> =
        coroutineScope {
            items.map { item -> async { resolveToPlayable(item) } }.awaitAll().filterNotNull()
        }

    private suspend fun resolveToPlayable(item: MediaItem): MediaItem? {
        if (item.localConfiguration != null) return item
        val mediaId = item.mediaId
        return when {
            mediaId.startsWith("ytm:") -> {
                val videoId = MediaIds.ytmVideoId(mediaId)?.takeIf { it.isNotBlank() } ?: return null
                val stream = core.resolveYtm(videoId).getOrNull() ?: return null
                if (stream.urlOrPath.isBlank()) return null
                item.buildUpon().setUri(Uri.parse(stream.urlOrPath)).build()
            }
            mediaId.startsWith("local:") -> {
                val trackId = MediaIds.localTrackId(mediaId) ?: return null
                val track = LibraryStore.localTrack(trackId) ?: return null
                if (track.localPath.isNullOrBlank()) return null
                track.toLocalMediaItem(CoverArtProvider.cachedCoverUri(this, track.id))
            }
            mediaId.startsWith("radio:") -> {
                val stationId = MediaIds.radioStationId(mediaId) ?: return null
                val station = radioStations().firstOrNull { it.id == stationId } ?: return null
                station.toMediaItem()
            }
            else -> null
        }
    }

    /**
     * Handles legacy `playFromSearch`/`prepareFromSearch` requests (and the optional
     * `search:` media id): voice commands for "Моя волна", radio stations and regular
     * artist/track queries go through the Rust core.
     */
    private suspend fun resolveSearchRequest(rawQuery: String): List<MediaItem> {
        val query = rawQuery.trim()
        if (query.isEmpty()) {
            val current = onPlayerThread { currentQueue() }
            if (current.isNotEmpty()) return current
            return waveQueue(MediaIds.WAVE_QUICK)
        }

        val lower = query.lowercase()
        if (lower.contains("мою волну") ||
            lower.contains("моя волна") ||
            lower.contains("my wave") ||
            lower == "волна" ||
            lower == "wave"
        ) {
            return waveQueue(MediaIds.WAVE_QUICK)
        }

        val radioName = extractRadioName(query)
        if (radioName != null) {
            val stations = radioStations()
            val match =
                if (radioName.isBlank()) {
                    stations.firstOrNull()
                } else {
                    stations.firstOrNull { station ->
                        station.name.contains(radioName, ignoreCase = true) ||
                            station.tags.any { it.contains(radioName, ignoreCase = true) } ||
                            station.countryCode.equals(radioName, ignoreCase = true)
                    }
                }
            if (match != null) {
                return listOf(match.toMediaItem())
            }
        }

        val ytmItems =
            core
                .searchYtm(query, VOICE_SEARCH_LIMIT)
                .getOrNull()
                .orEmpty()
                .filter { track ->
                    val videoId = track.youtubeId?.trim().orEmpty()
                    videoId.isNotEmpty() && !LibraryStore.isDisliked(MediaIds.ytmTrack(videoId))
                }.take(VOICE_QUEUE_LIMIT)
                .mapNotNull { it.toYtmMediaItem() }
        val resolvedYtm = resolveQueue(ytmItems)

        val localItems =
            LibraryStore
                .localTracks()
                .filter {
                    it.matchesQuery(query) &&
                        !LibraryStore.isDisliked(MediaIds.localTrack(it.id)) &&
                        !it.localPath.isNullOrBlank()
                }.take(VOICE_QUEUE_LIMIT)
                .map { it.toLocalMediaItem(CoverArtProvider.cachedCoverUri(this, it.id)) }

        val queue = (resolvedYtm + localItems).distinctBy { it.mediaId }
        if (queue.isNotEmpty()) return queue

        val current = onPlayerThread { currentQueue() }
        if (current.isNotEmpty()) return current

        return LibraryStore
            .localTracks()
            .filter { !LibraryStore.isDisliked(MediaIds.localTrack(it.id)) && !it.localPath.isNullOrBlank() }
            .take(MAX_LOCAL_QUEUE)
            .map { it.toLocalMediaItem(CoverArtProvider.cachedCoverUri(this, it.id)) }
    }

    private fun extractRadioName(query: String): String? {
        val lower = query.lowercase()
        for (prefix in RADIO_PREFIXES) {
            if (lower == prefix) return ""
            if (lower.startsWith("$prefix ")) {
                return query.substring(prefix.length).trim()
            }
        }
        return null
    }

    private suspend fun waveQueue(mediaId: String): List<MediaItem> {
        if (mediaId == MediaIds.WAVE_QUICK) {
            val recent = LibraryStore.recent()
            val favorites = LibraryStore.favorites()
            val local =
                LibraryStore
                    .localTracks()
                    .filter { !LibraryStore.isDisliked(MediaIds.localTrack(it.id)) && !it.localPath.isNullOrBlank() }
                    .map { it.toLocalMediaItem(CoverArtProvider.cachedCoverUri(this, it.id)) }
            val seed =
                (recent + favorites + local)
                    .filter { !LibraryStore.isDisliked(it.mediaId) }
                    .distinctBy { it.mediaId }
                    .take(WAVE_QUEUE_LIMIT)
            val resolvedSeed = resolveQueue(seed)
            if (resolvedSeed.isNotEmpty()) return resolvedSeed
        }

        val query =
            when (mediaId) {
                MediaIds.WAVE_PRESET_ROAD -> WAVE_QUERY_ROAD
                MediaIds.WAVE_PRESET_ENERGY -> WAVE_QUERY_ENERGY
                MediaIds.WAVE_PRESET_CALM -> WAVE_QUERY_CALM
                else -> WAVE_QUERY_DEFAULT
            }
        val tracks =
            core
                .searchYtm(query, WAVE_SEARCH_LIMIT)
                .getOrNull()
                .orEmpty()
                .filter { track ->
                    val videoId = track.youtubeId?.trim().orEmpty()
                    videoId.isNotEmpty() && !LibraryStore.isDisliked(MediaIds.ytmTrack(videoId))
                }.take(WAVE_QUEUE_LIMIT)
                .mapNotNull { it.toYtmMediaItem() }
        return resolveQueue(tracks).take(WAVE_QUEUE_LIMIT)
    }

    private fun searchQueryFor(metadata: MediaMetadata): String? {
        val artist =
            metadata.artist
                ?.toString()
                ?.trim()
                .orEmpty()
        val title =
            metadata.title
                ?.toString()
                ?.trim()
                .orEmpty()
        return listOf(artist, title)
            .filter { it.isNotEmpty() }
            .joinToString(" ")
            .takeIf { it.isNotBlank() }
    }

    private suspend fun waveFromCurrentTrack(): SessionResult {
        val current =
            onPlayerThread { player.currentMediaItem }
                ?: return SessionResult(SessionResult.RESULT_ERROR_INVALID_STATE)
        val query =
            searchQueryFor(current.mediaMetadata)
                ?: return SessionResult(SessionResult.RESULT_ERROR_INVALID_STATE)
        val currentVideoId = MediaIds.ytmVideoId(current.mediaId)
        val items =
            core
                .searchYtm(query, WAVE_SEARCH_LIMIT)
                .getOrNull()
                .orEmpty()
                .filter { track ->
                    val videoId = track.youtubeId?.trim().orEmpty()
                    videoId.isNotEmpty() &&
                        videoId != currentVideoId &&
                        !LibraryStore.isDisliked(MediaIds.ytmTrack(videoId))
                }.take(WAVE_QUEUE_LIMIT)
                .mapNotNull { it.toYtmMediaItem() }
        val resolved = resolveQueue(items)
        if (resolved.isNotEmpty()) {
            onPlayerThread {
                player.setMediaItems(resolved)
                player.prepare()
                player.play()
            }
            return SessionResult(SessionResult.RESULT_SUCCESS)
        }
        return nextInQueue()
    }

    private suspend fun findYtmReplacement(
        query: String,
        excludeVideoId: String?,
    ): MediaItem? {
        val results = core.searchYtm(query, 5u).getOrNull().orEmpty()
        val candidate =
            results.firstOrNull { track ->
                val videoId = track.youtubeId?.trim().orEmpty()
                videoId.isNotEmpty() &&
                    videoId != excludeVideoId &&
                    !LibraryStore.isDisliked(MediaIds.ytmTrack(videoId))
            } ?: return null
        val item = candidate.toYtmMediaItem() ?: return null
        return resolveToPlayable(item)
    }

    /**
     * Smart Replace: radio stations move to the next catalog station, local tracks switch to the
     * resolved YTM source, YTM tracks switch to a different search hit; if the core yields
     * nothing, playback advances to the next queue item.
     */
    private suspend fun smartReplace(): SessionResult {
        val current =
            onPlayerThread { player.currentMediaItem }
                ?: return SessionResult(SessionResult.RESULT_ERROR_INVALID_STATE)
        val mediaId = current.mediaId
        val replacement: MediaItem? =
            when {
                mediaId.startsWith("radio:") -> {
                    val stations = radioStations()
                    val index = stations.indexOfFirst { MediaIds.radioStation(it.id) == mediaId }
                    if (stations.size > 1 && index >= 0) {
                        stations[(index + 1) % stations.size].toMediaItem()
                    } else {
                        null
                    }
                }
                mediaId.startsWith("local:") -> {
                    val query = searchQueryFor(current.mediaMetadata)
                    if (query != null) findYtmReplacement(query, excludeVideoId = null) else null
                }
                mediaId.startsWith("ytm:") -> {
                    val query = searchQueryFor(current.mediaMetadata)
                    if (query != null) {
                        findYtmReplacement(query, excludeVideoId = MediaIds.ytmVideoId(mediaId))
                    } else {
                        null
                    }
                }
                else -> null
            }
        if (replacement != null) {
            onPlayerThread {
                player.setMediaItem(replacement)
                player.prepare()
                player.play()
            }
            return SessionResult(SessionResult.RESULT_SUCCESS)
        }
        return nextInQueue()
    }

    private suspend fun nextInQueue(): SessionResult =
        onPlayerThread {
            if (player.hasNextMediaItem()) {
                player.seekToNextMediaItem()
                if (!player.isPlaying) player.play()
                SessionResult(SessionResult.RESULT_SUCCESS)
            } else {
                SessionResult(SessionResult.RESULT_ERROR_INVALID_STATE)
            }
        }

    private suspend fun buildResumption(isForPlayback: Boolean): MediaSession.MediaItemsWithStartPosition {
        val snapshot =
            onPlayerThread {
                Triple(currentQueue(), player.currentMediaItemIndex, player.currentPosition)
            }
        val (queue, index, position) = snapshot
        if (queue.isNotEmpty()) {
            return resumptionResult(queue, index, position, isForPlayback)
        }

        val saved = readSavedPlaybackState()
        if (saved != null) {
            val resolved = resolveToPlayable(saved.item)
            if (resolved != null) {
                return resumptionResult(listOf(resolved), 0, saved.positionMs, isForPlayback)
            }
        }

        val fallback = waveQueue(MediaIds.WAVE_QUICK)
        if (fallback.isNotEmpty()) {
            return resumptionResult(fallback, 0, 0L, isForPlayback)
        }
        throw IllegalStateException("Nothing to resume")
    }

    private fun resumptionResult(
        items: List<MediaItem>,
        index: Int,
        positionMs: Long,
        isForPlayback: Boolean,
    ): MediaSession.MediaItemsWithStartPosition {
        val safeIndex = index.coerceIn(0, items.lastIndex)
        if (!isForPlayback) {
            return MediaSession.MediaItemsWithStartPosition(listOf(items[safeIndex]), 0, 0L)
        }
        return MediaSession.MediaItemsWithStartPosition(items, safeIndex, positionMs.coerceAtLeast(0L))
    }

    private fun currentQueue(): List<MediaItem> {
        val count = player.mediaItemCount
        if (count == 0) return emptyList()
        return (0 until count).map { player.getMediaItemAt(it) }
    }

    private fun persistCurrentState() {
        val item = player.currentMediaItem ?: return
        persistPlaybackState(item, player.currentPosition.coerceAtLeast(0L))
    }

    private fun persistPlaybackState(
        item: MediaItem,
        positionMs: Long,
    ) {
        val meta = item.mediaMetadata
        val obj = JSONObject()
        obj.put("mediaId", item.mediaId)
        obj.put("positionMs", positionMs)
        meta.title?.let { obj.put("title", it.toString()) }
        meta.artist?.let { obj.put("artist", it.toString()) }
        meta.albumTitle?.let { obj.put("album", it.toString()) }
        meta.artworkUri?.let { obj.put("artworkUri", it.toString()) }
        item.localConfiguration?.uri?.let { obj.put("uri", it.toString()) }
        if (meta.extras?.containsKey(EXTRA_IS_EXPLICIT) == true) {
            obj.put("explicit", meta.extras?.getBoolean(EXTRA_IS_EXPLICIT, false) ?: false)
        }
        prefs.edit().putString(KEY_LAST_PLAYBACK, obj.toString()).apply()
    }

    private fun readSavedPlaybackState(): SavedPlayback? {
        val raw = prefs.getString(KEY_LAST_PLAYBACK, null) ?: return null
        return try {
            val obj = JSONObject(raw)
            val mediaId = obj.optStringOrNull("mediaId") ?: return null
            val metadata =
                MediaMetadata
                    .Builder()
                    .setTitle(obj.optStringOrNull("title"))
                    .setArtist(obj.optStringOrNull("artist"))
                    .setAlbumTitle(obj.optStringOrNull("album"))
                    .setIsBrowsable(false)
                    .setIsPlayable(true)
                    .setExtras(
                        Bundle().apply {
                            putBoolean(EXTRA_IS_EXPLICIT, obj.optBoolean("explicit", false))
                        },
                    )
            obj.optStringOrNull("artworkUri")?.let { metadata.setArtworkUri(Uri.parse(it)) }
            val builder =
                MediaItem
                    .Builder()
                    .setMediaId(mediaId)
                    .setMediaMetadata(metadata.build())
            obj.optStringOrNull("uri")?.let { builder.setUri(Uri.parse(it)) }
            SavedPlayback(
                item = builder.build(),
                positionMs = obj.optLong("positionMs", 0L).coerceAtLeast(0L),
            )
        } catch (_: Exception) {
            null
        }
    }

    private data class SavedPlayback(
        val item: MediaItem,
        val positionMs: Long,
    )

    private fun JSONObject.optStringOrNull(key: String): String? =
        optString(key).takeIf { it.isNotBlank() && it != "null" }

    // ---------------------------------------------------------------------------------------------
    // Browse tree
    // ---------------------------------------------------------------------------------------------

    private fun rootMediaItem(): MediaItem = folderMediaItem(MediaIds.ROOT, getString(R.string.library_root_title))

    private fun rootChildren(): List<MediaItem> =
        listOf(
            folderMediaItem(MediaIds.WAVE, getString(R.string.node_wave)),
            folderMediaItem(MediaIds.LIBRARY, getString(R.string.node_library)),
            folderMediaItem(MediaIds.RADIO, getString(R.string.node_radio)),
            folderMediaItem(MediaIds.SMART_PLAYLISTS, getString(R.string.node_smart_playlists)),
        )

    private fun waveChildren(): List<MediaItem> =
        listOf(
            folderMediaItem(MediaIds.WAVE_QUICK, getString(R.string.node_wave_quick), playable = true),
            folderMediaItem(MediaIds.WAVE_PRESET_ROAD, getString(R.string.node_wave_preset_road), playable = true),
            folderMediaItem(MediaIds.WAVE_PRESET_ENERGY, getString(R.string.node_wave_preset_energy), playable = true),
            folderMediaItem(MediaIds.WAVE_PRESET_CALM, getString(R.string.node_wave_preset_calm), playable = true),
        )

    private fun libraryChildren(): List<MediaItem> =
        listOf(
            folderMediaItem(MediaIds.LIBRARY_FAVORITES, getString(R.string.node_library_favorites)),
            folderMediaItem(MediaIds.LIBRARY_PLAYLISTS, getString(R.string.node_library_playlists)),
            folderMediaItem(MediaIds.LIBRARY_RECENT, getString(R.string.node_library_recent)),
            folderMediaItem(MediaIds.LIBRARY_OFFLINE, getString(R.string.node_library_offline)),
        )

    private fun smartPlaylistFolders(): List<MediaItem> =
        listOf(
            folderMediaItem(MediaIds.SMART_LONG, getString(R.string.node_smart_long)),
            folderMediaItem(MediaIds.SMART_CUE, getString(R.string.node_smart_cue)),
            folderMediaItem(MediaIds.SMART_EXPLICIT, getString(R.string.node_smart_explicit)),
            folderMediaItem(MediaIds.SMART_LOSSLESS, getString(R.string.node_smart_lossless)),
        )

    private fun localMediaItems(tracks: List<NativeTrack>): List<MediaItem> =
        tracks
            .filter { !LibraryStore.isDisliked(MediaIds.localTrack(it.id)) && !it.localPath.isNullOrBlank() }
            .map { it.toLocalMediaItem(CoverArtProvider.cachedCoverUri(this, it.id)) }

    private fun smartPlaylistItems(mediaId: String): List<MediaItem> {
        val tracks = LibraryStore.localTracks()
        val filtered =
            when (mediaId) {
                MediaIds.SMART_LONG -> tracks.filter { it.durationMs.toLong() >= LONG_TRACK_MS }
                MediaIds.SMART_CUE -> tracks.filter { it.cueStartMs != null || it.cueEndMs != null }
                MediaIds.SMART_EXPLICIT -> tracks.filter { it.isExplicit }
                MediaIds.SMART_LOSSLESS -> tracks.filter { isLosslessPath(it.localPath) }
                else -> emptyList()
            }
        return localMediaItems(filtered)
    }

    private fun isLosslessPath(path: String?): Boolean {
        val extension = path?.substringAfterLast('.', "")?.lowercase().orEmpty()
        return extension in LOSSLESS_EXTENSIONS
    }

    private suspend fun childrenOf(parentId: String): List<MediaItem> =
        when (parentId) {
            MediaIds.ROOT -> rootChildren()
            MediaIds.WAVE -> waveChildren()
            MediaIds.LIBRARY -> libraryChildren()
            MediaIds.LIBRARY_FAVORITES -> LibraryStore.favorites().map { it.asPlayableLeaf() }
            MediaIds.LIBRARY_PLAYLISTS -> emptyList()
            MediaIds.LIBRARY_RECENT -> LibraryStore.recent().map { it.asPlayableLeaf() }
            MediaIds.LIBRARY_OFFLINE -> localMediaItems(LibraryStore.localTracks())
            MediaIds.RADIO -> radioStations().map { it.toMediaItem() }
            MediaIds.SMART_PLAYLISTS -> smartPlaylistFolders()
            MediaIds.SMART_LONG, MediaIds.SMART_CUE, MediaIds.SMART_EXPLICIT, MediaIds.SMART_LOSSLESS ->
                smartPlaylistItems(parentId)
            else -> emptyList()
        }

    private suspend fun itemForId(mediaId: String): MediaItem? {
        if (mediaId.isEmpty()) return null
        when (mediaId) {
            MediaIds.ROOT -> return rootMediaItem()
            MediaIds.WAVE -> return folderMediaItem(MediaIds.WAVE, getString(R.string.node_wave))
            MediaIds.LIBRARY -> return folderMediaItem(MediaIds.LIBRARY, getString(R.string.node_library))
            MediaIds.RADIO -> return folderMediaItem(MediaIds.RADIO, getString(R.string.node_radio))
            MediaIds.SMART_PLAYLISTS -> return folderMediaItem(
                MediaIds.SMART_PLAYLISTS,
                getString(R.string.node_smart_playlists),
            )
        }
        rootChildren().firstOrNull { it.mediaId == mediaId }?.let { return it }
        waveChildren().firstOrNull { it.mediaId == mediaId }?.let { return it }
        libraryChildren().firstOrNull { it.mediaId == mediaId }?.let { return it }
        smartPlaylistFolders().firstOrNull { it.mediaId == mediaId }?.let { return it }

        MediaIds.radioStationId(mediaId)?.let { stationId ->
            val station = radioStations().firstOrNull { it.id == stationId }
            if (station != null) return station.toMediaItem()
        }
        MediaIds.localTrackId(mediaId)?.let { trackId ->
            val track = LibraryStore.localTrack(trackId)
            if (track != null) {
                return track.toLocalMediaItem(CoverArtProvider.cachedCoverUri(this, track.id))
            }
        }
        MediaIds.ytmVideoId(mediaId)?.let {
            LibraryStore.recent().firstOrNull { item -> item.mediaId == mediaId }?.let { return it }
            LibraryStore.favorites().firstOrNull { item -> item.mediaId == mediaId }?.let { return it }
            return MediaItem.Builder().setMediaId(mediaId).build()
        }
        LibraryStore.favorites().firstOrNull { it.mediaId == mediaId }?.let { return it.asPlayableLeaf() }
        LibraryStore.recent().firstOrNull { it.mediaId == mediaId }?.let { return it.asPlayableLeaf() }
        return null
    }

    private suspend fun radioStations(): List<RadioStation> {
        radioCache?.let { return it }
        val loaded =
            withContext(Dispatchers.IO) {
                val stations = RadioCatalog.load(applicationContext)
                runCatching { OmniDatabase.get(applicationContext).upsertRadioStations(stations) }
                stations
            }
        radioCache = loaded
        return loaded
    }

    // ---------------------------------------------------------------------------------------------
    // Search
    // ---------------------------------------------------------------------------------------------

    private suspend fun searchAll(rawQuery: String): List<MediaItem> {
        val query = rawQuery.trim()
        if (query.isEmpty()) return emptyList()
        val items = ArrayList<MediaItem>()

        val ytmResults = core.searchYtm(query, YTM_SEARCH_LIMIT).getOrNull().orEmpty()
        for (track in ytmResults) {
            val videoId = track.youtubeId?.trim().orEmpty()
            if (videoId.isEmpty() || LibraryStore.isDisliked(MediaIds.ytmTrack(videoId))) continue
            track.toYtmMediaItem()?.let { items.add(it) }
            if (items.size >= MAX_SEARCH_RESULTS) break
        }

        if (items.size < MAX_SEARCH_RESULTS) {
            val local =
                LibraryStore.localTracks().filter {
                    it.matchesQuery(query) &&
                        !LibraryStore.isDisliked(MediaIds.localTrack(it.id)) &&
                        !it.localPath.isNullOrBlank()
                }
            for (track in local) {
                items.add(track.toLocalMediaItem(CoverArtProvider.cachedCoverUri(this, track.id)))
                if (items.size >= MAX_SEARCH_RESULTS) break
            }
        }

        if (items.size < MAX_SEARCH_RESULTS) {
            val stations =
                radioStations().filter { station ->
                    station.name.contains(query, ignoreCase = true) ||
                        station.countryCode.equals(query, ignoreCase = true) ||
                        station.tags.any { it.contains(query, ignoreCase = true) }
                }
            for (station in stations) {
                items.add(station.toMediaItem())
                if (items.size >= MAX_SEARCH_RESULTS) break
            }
        }

        return items.distinctBy { it.mediaId }.take(MAX_SEARCH_RESULTS)
    }

    private fun cacheSearch(
        query: String,
        results: List<MediaItem>,
    ) {
        if (searchCache.size >= MAX_SEARCH_CACHE_ENTRIES) {
            searchCache.clear()
        }
        searchCache[query] = results
    }

    private fun <T> paginate(
        all: List<T>,
        page: Int,
        pageSize: Int,
    ): List<T> {
        val effectivePageSize = if (pageSize <= 0 || pageSize > MAX_PAGE_SIZE) MAX_PAGE_SIZE else pageSize
        val safePage = page.coerceAtLeast(0)
        val from = safePage.toLong() * effectivePageSize
        if (from >= all.size) return emptyList()
        val to = minOf(all.size.toLong(), from + effectivePageSize).toInt()
        return all.subList(from.toInt(), to)
    }

    // ---------------------------------------------------------------------------------------------
    // Artwork grants
    // ---------------------------------------------------------------------------------------------

    private fun grantArtworkToController(controller: MediaSession.ControllerInfo) {
        val uri = player.currentMediaItem?.mediaMetadata?.artworkUri ?: return
        grantArtwork(controller, uri)
    }

    private fun grantArtworkToControllers(item: MediaItem) {
        val uri = item.mediaMetadata.artworkUri ?: return
        val session = mediaSession ?: return
        for (controller in session.connectedControllers) {
            grantArtwork(controller, uri)
        }
    }

    private fun grantArtwork(
        controller: MediaSession.ControllerInfo,
        uri: Uri,
    ) {
        if (uri.scheme != "content" || uri.authority != CoverArtProvider.AUTHORITY) return
        try {
            grantUriPermission(controller.packageName, uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } catch (_: SecurityException) {
            // The controller may already be disconnected; artwork is simply unavailable.
        }
    }

    // ---------------------------------------------------------------------------------------------
    // MediaLibrarySession.Callback
    // ---------------------------------------------------------------------------------------------

    @OptIn(UnstableApi::class)
    private inner class PlaybackCallback : MediaLibrarySession.Callback {
        override fun onConnect(
            session: MediaSession,
            controller: MediaSession.ControllerInfo,
        ): MediaSession.ConnectionResult {
            val sessionCommands =
                MediaSession.ConnectionResult.DEFAULT_SESSION_AND_LIBRARY_COMMANDS
                    .buildUpon()
                    .add(customCommand(ACTION_LIKE))
                    .add(customCommand(ACTION_DISLIKE))
                    .add(customCommand(ACTION_WAVE_FROM_TRACK))
                    .add(customCommand(ACTION_REWIND_15))
                    .add(customCommand(ACTION_FORWARD_30))
                    .add(customCommand(ACTION_SMART_REPLACE))
                    .build()
            grantArtworkToController(controller)
            return MediaSession.ConnectionResult
                .AcceptedResultBuilder(session, controller)
                .setAvailableSessionCommands(sessionCommands)
                .build()
        }

        override fun onCustomCommand(
            session: MediaSession,
            controller: MediaSession.ControllerInfo,
            customCommand: SessionCommand,
            args: Bundle,
        ): ListenableFuture<SessionResult> =
            when (customCommand.customAction) {
                ACTION_LIKE -> Futures.immediateFuture(handleRating(like = true))
                ACTION_DISLIKE -> Futures.immediateFuture(handleRating(like = false))
                ACTION_REWIND_15 -> Futures.immediateFuture(seekBy(-REWIND_MS))
                ACTION_FORWARD_30 -> Futures.immediateFuture(seekBy(FORWARD_MS))
                ACTION_WAVE_FROM_TRACK -> future { waveFromCurrentTrack() }
                ACTION_SMART_REPLACE -> future { smartReplace() }
                else -> super.onCustomCommand(session, controller, customCommand, args)
            }

        override fun onAddMediaItems(
            mediaSession: MediaSession,
            controller: MediaSession.ControllerInfo,
            mediaItems: MutableList<MediaItem>,
        ): ListenableFuture<List<MediaItem>> =
            future {
                val resolved = ArrayList<MediaItem>()
                for (item in mediaItems) {
                    resolved.addAll(resolveRequest(item))
                }
                resolved
            }

        override fun onPlaybackResumption(
            mediaSession: MediaSession,
            controller: MediaSession.ControllerInfo,
            isForPlayback: Boolean,
        ): ListenableFuture<MediaSession.MediaItemsWithStartPosition> =
            future {
                buildResumption(isForPlayback)
            }

        override fun onGetLibraryRoot(
            session: MediaLibrarySession,
            browser: MediaSession.ControllerInfo,
            params: LibraryParams?,
        ): ListenableFuture<LibraryResult<MediaItem>> {
            val root =
                when {
                    params?.isRecent == true ->
                        folderMediaItem(
                            MediaIds.LIBRARY_RECENT,
                            getString(R.string.node_library_recent),
                        )
                    params?.isOffline == true ->
                        folderMediaItem(
                            MediaIds.LIBRARY_OFFLINE,
                            getString(R.string.node_library_offline),
                        )
                    else -> rootMediaItem()
                }
            return Futures.immediateFuture(LibraryResult.ofItem(root, params))
        }

        override fun onGetItem(
            session: MediaLibrarySession,
            browser: MediaSession.ControllerInfo,
            mediaId: String,
        ): ListenableFuture<LibraryResult<MediaItem>> =
            future {
                val item = itemForId(mediaId)
                if (item != null) {
                    LibraryResult.ofItem(item, null)
                } else {
                    LibraryResult.ofError(LibraryResult.RESULT_ERROR_BAD_VALUE)
                }
            }

        override fun onGetChildren(
            session: MediaLibrarySession,
            browser: MediaSession.ControllerInfo,
            parentId: String,
            page: Int,
            pageSize: Int,
            params: LibraryParams?,
        ): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> =
            future {
                try {
                    val all = childrenOf(parentId)
                    LibraryResult.ofItemList(paginate(all, page, pageSize), params)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Throwable) {
                    LibraryResult.ofError(LibraryResult.RESULT_ERROR_UNKNOWN, params)
                }
            }

        override fun onSearch(
            session: MediaLibrarySession,
            browser: MediaSession.ControllerInfo,
            query: String,
            params: LibraryParams?,
        ): ListenableFuture<LibraryResult<Void>> {
            if (query.isBlank()) {
                return Futures.immediateFuture(LibraryResult.ofVoid(params))
            }
            return future {
                try {
                    val results = searchAll(query)
                    cacheSearch(query, results)
                    session.notifySearchResultChanged(browser, query, results.size, params)
                    // Play the best match after resolving it through the Rust core (searchYtm
                    // -> resolveYtm for YTM hits; local/radio items already carry their URI).
                    val first = results.firstOrNull()
                    if (first != null) {
                        val playable = resolveToPlayable(first)
                        if (playable != null) {
                            onPlayerThread {
                                player.setMediaItem(playable)
                                player.prepare()
                                player.play()
                            }
                        }
                    }
                    LibraryResult.ofVoid(params)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Throwable) {
                    LibraryResult.ofError(LibraryResult.RESULT_ERROR_UNKNOWN, params)
                }
            }
        }

        override fun onGetSearchResult(
            session: MediaLibrarySession,
            browser: MediaSession.ControllerInfo,
            query: String,
            page: Int,
            pageSize: Int,
            params: LibraryParams?,
        ): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> =
            future {
                try {
                    val results = searchCache[query] ?: searchAll(query).also { cacheSearch(query, it) }
                    LibraryResult.ofItemList(paginate(results, page, pageSize), params)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Throwable) {
                    LibraryResult.ofError(LibraryResult.RESULT_ERROR_UNKNOWN, params)
                }
            }
    }

    companion object {
        const val SETTING_DSP_CONFIG = "dsp_config_json"

        @Volatile
        private var instance: PlaybackService? = null

        fun requestTrackerFlush() {
            instance?.flushTrackers()
        }

        /** Persists the full DspConfig JSON and re-applies EQ immediately if the service is alive. */
        fun applyDspConfig(
            context: Context,
            configJson: String,
        ) {
            val appContext = context.applicationContext
            runCatching { OmniDatabase.get(appContext).putSetting(SETTING_DSP_CONFIG, configJson) }
            val active = instance ?: return
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                active.applyEqualizer(EqDefaults.parseConfig(configJson))
            }
        }

        fun storedDspConfig(context: Context): String? =
            runCatching { OmniDatabase.get(context.applicationContext).getSetting(SETTING_DSP_CONFIG) }.getOrNull()

        const val ACTION_LIKE = "dev.thodstein.omnimusic.native.action.LIKE"
        const val ACTION_DISLIKE = "dev.thodstein.omnimusic.native.action.DISLIKE"
        const val ACTION_WAVE_FROM_TRACK = "dev.thodstein.omnimusic.native.action.WAVE_FROM_TRACK"
        const val ACTION_REWIND_15 = "dev.thodstein.omnimusic.native.action.REWIND_15"
        const val ACTION_FORWARD_30 = "dev.thodstein.omnimusic.native.action.FORWARD_30"
        const val ACTION_SMART_REPLACE = "dev.thodstein.omnimusic.native.action.SMART_REPLACE"

        private const val USER_AGENT =
            "OmniMusic/0.1 (Android native; +https://github.com/thodstein/OmniMusic)"
        private const val PREFS_NAME = "omnimusic_native_playback"
        private const val KEY_LAST_PLAYBACK = "last_playback_v1"

        private const val REWIND_MS = 15_000L
        private const val FORWARD_MS = 30_000L
        private const val LONG_TRACK_MS = 10 * 60 * 1000L
        private const val MAX_PAGE_SIZE = 50
        private const val MAX_SEARCH_RESULTS = 50
        private const val MAX_SEARCH_CACHE_ENTRIES = 16
        private const val VOICE_SEARCH_LIMIT: UInt = 8u
        private const val VOICE_QUEUE_LIMIT = 5
        private const val WAVE_SEARCH_LIMIT: UInt = 10u
        private const val WAVE_QUEUE_LIMIT = 5
        private const val YTM_SEARCH_LIMIT: UInt = 20u
        private const val MAX_LOCAL_QUEUE = 25

        private const val WAVE_QUERY_ROAD = "road trip rock mix"
        private const val WAVE_QUERY_ENERGY = "upbeat dance hits"
        private const val WAVE_QUERY_CALM = "calm ambient chillout"
        private const val WAVE_QUERY_DEFAULT = "popular music mix"

        private val RADIO_PREFIXES = listOf("включи радио", "включи radio", "радио", "radio")
        private val LOSSLESS_EXTENSIONS = setOf("flac", "wav", "ape", "alac", "dsf", "dff", "aiff", "aif")
    }
}
