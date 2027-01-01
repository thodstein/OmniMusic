package dev.thodstein.omnimusic.native

import android.content.Context
import android.content.SharedPreferences
import androidx.media3.common.MediaItem
import androidx.media3.session.MediaController
import dev.thodstein.omnimusic.core.NativeTrack
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * User preferences for the 1.0.0 features (non-secret toggles only).
 *
 * Secrets (Spotify `sp_dc`/`sp_key`, YouTube cookie, Deezer ARL, Qobuz token) never live here —
 * they are stored exclusively in [SecureSecretStore].
 */
internal object NativeFeatureSettings {
    private const val PREFS_NAME = "omnimusic_native_features"
    private const val KEY_DEEZER_LOG_LISTEN = "deezer_log_listen"
    private const val KEY_CHARTS_PROVIDER = "charts_provider"
    private const val KEY_CHARTS_COUNTRY = "charts_country"
    private const val KEY_SPOTIFY_CANVAS = "spotify_canvas_art"

    private fun prefs(context: Context): SharedPreferences =
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun deezerLogListenEnabled(context: Context): Boolean = prefs(context).getBoolean(KEY_DEEZER_LOG_LISTEN, false)

    fun setDeezerLogListenEnabled(
        context: Context,
        enabled: Boolean,
    ) {
        prefs(context).edit().putBoolean(KEY_DEEZER_LOG_LISTEN, enabled).apply()
    }

    fun chartsProvider(context: Context): String =
        normalizeChartsProvider(prefs(context).getString(KEY_CHARTS_PROVIDER, CHARTS_PROVIDER_DEEZER))

    fun chartsCountry(context: Context): String? =
        normalizeChartsCountry(prefs(context).getString(KEY_CHARTS_COUNTRY, ""))

    fun setChartsSelection(
        context: Context,
        provider: String,
        country: String?,
    ) {
        prefs(context)
            .edit()
            .putString(KEY_CHARTS_PROVIDER, normalizeChartsProvider(provider))
            .putString(KEY_CHARTS_COUNTRY, normalizeChartsCountry(country).orEmpty())
            .apply()
    }

    fun spotifyCanvasEnabled(context: Context): Boolean = prefs(context).getBoolean(KEY_SPOTIFY_CANVAS, false)

    fun setSpotifyCanvasEnabled(
        context: Context,
        enabled: Boolean,
    ) {
        prefs(context).edit().putBoolean(KEY_SPOTIFY_CANVAS, enabled).apply()
    }
}

/**
 * Persists and applies streaming account credentials. Secrets go to [SecureSecretStore]; the Rust
 * registry is configured with `accountsConfigure` so restored credentials survive app restarts.
 */
internal object NativeAccountsStore {
    private fun secret(
        context: Context,
        key: String,
    ): String = runCatching { SecureSecretStore.get(context.applicationContext, key) }.getOrNull().orEmpty()

    fun storedSpotifySpDc(context: Context): String =
        sanitizeAccountSecret(secret(context, AccountSecretKeys.SPOTIFY_SP_DC))

    fun storedSpotifySpKey(context: Context): String =
        sanitizeAccountSecret(secret(context, AccountSecretKeys.SPOTIFY_SP_KEY))

    fun storedYoutubeCookie(context: Context): String =
        normalizeCookieHeader(secret(context, AccountSecretKeys.YOUTUBE_COOKIE)).orEmpty()

    /** Applies the stored Spotify/YouTube secrets to the Rust runtime and reads the status. */
    suspend fun restore(
        context: Context,
        core: OmniCore,
    ): Result<AccountsStatus> {
        val result =
            core.accountsConfigure(
                spotifySpDc = storedSpotifySpDc(context),
                spotifySpKey = storedSpotifySpKey(context),
                youtubeCookie = storedYoutubeCookie(context),
            )
        return result.fold(
            onSuccess = { raw -> Result.success(parseAccountsStatus(raw)) },
            onFailure = { error -> Result.failure(error) },
        )
    }

    /** Current account status without touching the stored secrets. */
    suspend fun status(core: OmniCore): Result<AccountsStatus> = core.accountsStatus()

    /**
     * Verifies `sp_dc`/`sp_key` through `spotifyLogin`, stores them in secure storage and
     * re-applies the account registry (keeping the freshly fetched profile because the credentials
     * are unchanged at that point).
     */
    suspend fun loginSpotify(
        context: Context,
        core: OmniCore,
        spDcRaw: String,
        spKeyRaw: String,
    ): Result<String> {
        val spDc =
            when (val validation = validateAccountSecret(spDcRaw)) {
                is SecretValidation.Valid -> validation.value
                SecretValidation.Empty -> return Result.failure(OmniCoreException("Spotify: укажите sp_dc cookie"))
                is SecretValidation.Invalid -> {
                    return Result.failure(
                        OmniCoreException(secretValidationMessage("Spotify sp_dc", validation.reason)),
                    )
                }
            }
        val spKey =
            when (val validation = validateAccountSecret(spKeyRaw)) {
                is SecretValidation.Valid -> validation.value
                is SecretValidation.Invalid -> {
                    return Result.failure(
                        OmniCoreException(secretValidationMessage("Spotify sp_key", validation.reason)),
                    )
                }
                SecretValidation.Empty -> ""
            }
        val login = core.spotifyLogin(spDc, spKey)
        if (login.isFailure) return login
        SecureSecretStore.put(context.applicationContext, AccountSecretKeys.SPOTIFY_SP_DC, spDc)
        if (spKey.isEmpty()) {
            SecureSecretStore.remove(context.applicationContext, AccountSecretKeys.SPOTIFY_SP_KEY)
        } else {
            SecureSecretStore.put(context.applicationContext, AccountSecretKeys.SPOTIFY_SP_KEY, spKey)
        }
        core.accountsConfigure(
            spotifySpDc = spDc,
            spotifySpKey = spKey,
            youtubeCookie = storedYoutubeCookie(context),
        )
        return login
    }

    /** Clears the Spotify session in the Rust runtime and removes the stored secrets. */
    suspend fun logoutSpotify(
        context: Context,
        core: OmniCore,
    ): Result<AccountsStatus> {
        val result = core.spotifyLogout()
        AccountSecretKeys.SPOTIFY_KEYS.forEach { SecureSecretStore.remove(context.applicationContext, it) }
        clearWebLoginCookies()
        return result.fold(
            onSuccess = { raw -> Result.success(parseAccountsStatus(raw)) },
            onFailure = { error -> Result.failure(error) },
        )
    }

    /** Verifies and stores a YouTube cookie header (requires `SAPISID`/`__Secure-3PAPISID`). */
    suspend fun loginYoutube(
        context: Context,
        core: OmniCore,
        cookieRaw: String,
    ): Result<String> {
        val cookie =
            normalizeCookieHeader(cookieRaw)
                ?: return Result.failure(OmniCoreException("YouTube: вставьте cookie из браузера"))
        val login = core.youtubeLogin(cookie)
        if (login.isFailure) return login
        SecureSecretStore.put(context.applicationContext, AccountSecretKeys.YOUTUBE_COOKIE, cookie)
        core.accountsConfigure(
            spotifySpDc = storedSpotifySpDc(context),
            spotifySpKey = storedSpotifySpKey(context),
            youtubeCookie = cookie,
        )
        return login
    }

    /** Clears the YouTube session in the Rust runtime and removes the stored cookie. */
    suspend fun logoutYoutube(
        context: Context,
        core: OmniCore,
    ): Result<AccountsStatus> {
        val result = core.youtubeLogout()
        AccountSecretKeys.YOUTUBE_KEYS.forEach { SecureSecretStore.remove(context.applicationContext, it) }
        clearWebLoginCookies()
        return result.fold(
            onSuccess = { raw -> Result.success(parseAccountsStatus(raw)) },
            onFailure = { error -> Result.failure(error) },
        )
    }
}

private fun secretValidationMessage(
    label: String,
    reason: SecretInvalidReason,
): String =
    when (reason) {
        SecretInvalidReason.TOO_LONG ->
            "$label: значение слишком длинное (максимум $MAX_ACCOUNT_SECRET_LENGTH символов)"
        SecretInvalidReason.WHITESPACE_OR_CONTROL ->
            "$label: значение не должно содержать пробелы и управляющие символы"
    }

/**
 * Deezer/Qobuz login adapters used by the WebView login screen: verifies the captured secret
 * through the Rust core, persists it in [SecureSecretStore] and re-applies the source registry.
 */
internal object NativeSourceLogin {
    /** Verifies the Deezer ARL, stores it and pushes all source secrets into the Rust registry. */
    suspend fun applyDeezerArl(
        context: Context,
        core: OmniCore,
        arlRaw: String,
    ): Result<Unit> {
        val arl = arlRaw.trim()
        if (arl.isEmpty() || arl.any { it.isISOControl() }) {
            return Result.failure(OmniCoreException("Deezer: ARL не найден"))
        }
        val (mode, socksPort) = core.currentRouteForSources()
        val login = core.deezerLogin(arl, mode, socksPort)
        if (login.isFailure) return Result.failure(login.exceptionOrNull() ?: OmniCoreException("Deezer: ошибка входа"))
        SecureSecretStore.put(context.applicationContext, SourceSecrets.DEEZER_ARL, arl)
        if (NativeSourcesCodec.configureStoredSources(context, core).isFailure) {
            return Result.failure(OmniCoreException("Deezer: не удалось применить настройки источников"))
        }
        clearWebLoginCookies()
        return Result.success(Unit)
    }

    /** Validates the Qobuz user token, stores the returned credentials and re-applies sources. */
    suspend fun applyQobuzToken(
        context: Context,
        core: OmniCore,
        tokenRaw: String,
    ): Result<Unit> {
        val token = tokenRaw.trim()
        if (token.isEmpty() || token.any { it.isWhitespace() || it.isISOControl() }) {
            return Result.failure(OmniCoreException("Qobuz: токен не найден"))
        }
        val (mode, socksPort) = core.currentRouteForSources()
        val login = core.qobuzLoginToken(token, mode, socksPort)
        val raw = login.getOrElse { return Result.failure(it) }
        val credentials =
            parseQobuzCredentials(raw)
                ?: return Result.failure(OmniCoreException("Qobuz: некорректный ответ входа"))
        val storedEmail =
            runCatching { SecureSecretStore.get(context.applicationContext, SourceSecrets.QOBUZ_EMAIL) }
                .getOrNull()
                .orEmpty()
        NativeSourcesCodec.persistQobuzCredentials(context, credentials, storedEmail)
        if (NativeSourcesCodec.configureStoredSources(context, core).isFailure) {
            return Result.failure(OmniCoreException("Qobuz: не удалось применить настройки источников"))
        }
        clearWebLoginCookies()
        return Result.success(Unit)
    }
}

// ---- Shared UI helpers ----------------------------------------------------------------------

/** Result of importing remote tracks into a local playlist. */
internal data class LocalPlaylistImportResult(
    val playlistId: String,
    val added: Int,
    val total: Int,
)

/**
 * Converts a [NativeTrack] into the canonical [TrackRecord] used by [OmniDatabase]. Stream URLs
 * and malformed source hints are dropped so only stable remote ids are persisted.
 */
internal fun trackRecordFromNativeTrack(track: NativeTrack): TrackRecord {
    val hints = trackSourceHints(track.sourceHints, track.youtubeId)
    val fallbackId = "${track.title.trim()}|${track.artists.joinToString(",").trim()}"
    val id = track.id.trim().ifEmpty { fallbackId }
    return TrackRecord(
        id = id,
        title = track.title,
        artists = track.artists,
        album = track.album,
        durationMs = track.durationMs.toLong().coerceAtLeast(0L),
        isrc = track.isrc,
        isExplicit = track.isExplicit,
        localPath = track.localPath,
        coverUrl = track.coverUrl,
        sourceHints = hints,
    )
}

/**
 * Saves [tracks] into a local playlist without creating duplicates:
 * - an existing non-smart playlist with the same normalized [name] is reused;
 * - a track whose `track_sources(source_id, remote_id)` pair already exists reuses that local
 *   track id instead of inserting a new UUID row;
 * - existing playlist/track pairs are skipped by [OmniDatabase.addTrackToPlaylist].
 *
 * SQLite work and mapping run on [Dispatchers.IO] so callers on the main dispatcher never block
 * Compose frames; the result is returned back on the caller's dispatcher.
 */
internal suspend fun saveTracksToLocalPlaylist(
    db: OmniDatabase,
    name: String,
    description: String?,
    tracks: List<NativeTrack>,
): LocalPlaylistImportResult =
    withContext(Dispatchers.IO) {
        val playlistName = normalizePlaylistName(name).ifEmpty { "Импорт" }
        val playlistId =
            db.findPlaylistByName(playlistName)
                ?: db.createPlaylist(
                    playlistName,
                    description?.trim()?.takeIf { it.isNotEmpty() },
                )
        var added = 0
        for (track in tracks) {
            val base = trackRecordFromNativeTrack(track)
            if (base.id.isBlank()) continue
            val existingId =
                matchExistingTrackId(trackSourceKeys(base.sourceHints)) { sourceId, remoteId ->
                    db.findTrackIdBySourceRemoteId(sourceId, remoteId)
                }
            val record = if (existingId != null) base.copy(id = existingId) else base
            if (runCatching { db.addTrackToPlaylist(playlistId, record) }.getOrDefault(false)) {
                added++
            }
        }
        LocalPlaylistImportResult(playlistId = playlistId, added = added, total = tracks.size)
    }

/**
 * Plays [tracks] on the connected [MediaController] starting at [startIndex], using the same
 * playable-item conversion as the main tabs. Returns `false` when nothing could be queued.
 */
internal fun playTrackQueueOn(
    controller: MediaController?,
    context: Context,
    tracks: List<NativeTrack>,
    startIndex: Int = 0,
): Boolean {
    val active = controller ?: return false
    val playable =
        tracks.mapNotNull { track ->
            val item = track.toPlayableMediaItem(CoverArtProvider.cachedCoverUri(context, track.id))
            item?.let { track to it }
        }
    if (playable.isEmpty()) return false
    val items = playable.map { it.second }
    val requestedId = tracks.getOrNull(startIndex)?.id
    val resolvedStart =
        playable.indexOfFirst { it.first.id == requestedId }.takeIf { it >= 0 } ?: 0
    active.setMediaItems(items, resolvedStart, 0L)
    active.prepare()
    active.play()
    return true
}

/** Appends [tracks] to the end of the current queue; returns the number of queued items. */
internal fun enqueueTracksOn(
    controller: MediaController?,
    context: Context,
    tracks: List<NativeTrack>,
): Int {
    val active = controller ?: return 0
    val items =
        tracks.mapNotNull { track ->
            track.toPlayableMediaItem(CoverArtProvider.cachedCoverUri(context, track.id))
        }
    if (items.isEmpty()) return 0
    active.addMediaItems(items)
    return items.size
}

/**
 * Reports one listen to Deezer when the "Deezer listen log" preference is on and the playing
 * media item carries a Deezer id in its source hints. Failures are ignored (logging must never
 * break playback).
 */
internal suspend fun maybeLogDeezerListen(
    core: OmniCore,
    context: Context,
    mediaItem: MediaItem?,
) {
    if (mediaItem == null) return
    if (!NativeFeatureSettings.deezerLogListenEnabled(context)) return
    val hints = sourceHintsFromBundle(mediaItem.mediaMetadata.extras)
    val deezerId = hints["deezer"]?.trim().orEmpty()
    if (deezerId.isEmpty() || deezerId.contains("://")) return
    core.deezerLogListen(deezerId)
}
