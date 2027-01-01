package dev.thodstein.omnimusic.native

import android.content.Context
import dev.thodstein.omnimusic.core.NativeAutoEqModel
import dev.thodstein.omnimusic.core.NativeCatalogResult
import dev.thodstein.omnimusic.core.NativeCore
import dev.thodstein.omnimusic.core.NativeRadioStation
import dev.thodstein.omnimusic.core.NativeRouteDecision
import dev.thodstein.omnimusic.core.NativeScanReport
import dev.thodstein.omnimusic.core.NativeStreamResult
import dev.thodstein.omnimusic.core.NativeTrack
import dev.thodstein.omnimusic.core.NativeVpnNode
import dev.thodstein.omnimusic.core.NativeVpnStatus
import dev.thodstein.omnimusic.core.NativeWavePlan
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.util.concurrent.ExecutionException

class OmniCoreException(
    message: String,
    cause: Throwable? = null,
) : Exception(message, cause)

/**
 * Coroutine-friendly wrapper around the UniFFI-generated [NativeCore].
 *
 * Every JNA call runs on [Dispatchers.IO]. [BridgeException] and native loading failures are
 * converted into failed [Result]s with a human-readable message; callers never crash on a
 * missing shared library or a Rust-side error.
 */
class OmniCore private constructor(
    context: Context,
) {
    private val appContext = context.applicationContext
    private val coreLock = Any()
    private var core: NativeCore? = null
    private var coreLoadError: Throwable? = null

    private val vpnInitMutex = Mutex()

    @Volatile
    private var vpnInitialized = false

    private fun nativeCore(): NativeCore {
        synchronized(coreLock) {
            core?.let { return it }
            coreLoadError?.let { throw it }
            return try {
                NativeCore().also { core = it }
            } catch (t: Throwable) {
                coreLoadError = t
                throw t
            }
        }
    }

    private data class Route(
        val mode: String,
        val socksPort: UShort?,
    )

    private fun currentRoute(): Route {
        val status = nativeCore().vpnStatus()
        val route =
            PlaybackRouteResolver.resolve(
                vpnState = status.state,
                vpnRequestedMode = status.mode,
                proxyHost = status.proxyHost,
                proxyPort = status.proxyPort.toInt(),
                vpnOnlySelected = VpnPreferences.isVpnOnlySelected(appContext),
            )
        return Route(route.mode, route.socksPort)
    }

    /**
     * Current route (mode + loopback SOCKS port) for source login calls made outside
     * [OmniCore], for example restoring saved credentials at app start. Falls back to a
     * direct route when the VPN status is unavailable.
     */
    internal fun currentRouteForSources(): Pair<String, UShort?> =
        runCatching { currentRoute() }
            .map { it.mode to it.socksPort }
            .getOrElse { VPN_MODE_DIRECT_ONLY to null }

    /** Synchronous VPN status snapshot for ExoPlayer's data-source factory (called off main). */
    fun vpnStatusSnapshot(): NativeVpnStatus? = runCatching { nativeCore().vpnStatus() }.getOrNull()

    suspend fun coreVersion(): Result<String> = call { nativeCore().coreVersion() }

    suspend fun scanLocalLibrary(root: String): Result<NativeScanReport> =
        call {
            nativeCore().scanLocalLibrary(root)
        }

    suspend fun searchYtm(
        query: String,
        limit: UInt = DEFAULT_SEARCH_LIMIT,
    ): Result<List<NativeTrack>> =
        call {
            val route = currentRoute()
            nativeCore().searchYtm(query, limit, route.mode, route.socksPort)
        }

    suspend fun resolveYtm(
        videoId: String,
        maxBitrateKbps: UInt? = null,
    ): Result<NativeStreamResult> =
        call {
            val route = currentRoute()
            nativeCore().resolveYtm(videoId, route.mode, route.socksPort, maxBitrateKbps)
        }

    suspend fun resolveCatalogTrack(
        title: String,
        artists: List<String>,
        album: String? = null,
        durationMs: ULong = 0u,
        isrc: String? = null,
        youtubeId: String? = null,
        maxBitrateKbps: UInt? = null,
        sourceHints: Map<String, String> = emptyMap(),
    ): Result<NativeStreamResult> =
        call {
            val route = currentRoute()
            nativeCore().resolveCatalogTrack(
                title,
                artists,
                album?.trim()?.takeIf { it.isNotEmpty() },
                durationMs,
                isrc?.trim()?.takeIf { it.isNotEmpty() },
                youtubeId?.trim()?.takeIf { it.isNotEmpty() },
                route.mode,
                route.socksPort,
                maxBitrateKbps,
                sourceHints,
            )
        }

    suspend fun publicKeysJson(): Result<String> = call { nativeCore().publicKeysJson() }

    suspend fun classifyRoute(
        hostOrUrl: String,
        mode: String = VPN_MODE_AUTO,
    ): Result<NativeRouteDecision> =
        call {
            nativeCore().classifyRoute(hostOrUrl, mode)
        }

    /**
     * Registers the sing-box sidecar with the Rust engine on a background thread. The binary is
     * looked up in `applicationInfo.nativeLibraryDir/libsingbox.so`.
     */
    suspend fun ensureVpnInitialized(): Result<NativeVpnStatus> =
        vpnInitMutex.withLock {
            if (vpnInitialized) {
                return@withLock call { nativeCore().vpnStatus() }
            }
            val result =
                call {
                    val binary = File(appContext.applicationInfo.nativeLibraryDir, SINGBOX_LIBRARY)
                    if (!binary.isFile) {
                        throw OmniCoreException("sing-box binary not found: ${binary.absolutePath}")
                    }
                    nativeCore().vpnInitialize(binary.absolutePath)
                }
            if (result.isSuccess) {
                vpnInitialized = true
            }
            result
        }

    suspend fun vpnStart(
        mode: String = VPN_MODE_AUTO,
        port: UShort = DEFAULT_VPN_PORT,
        nodePayload: String? = null,
    ): Result<NativeVpnStatus> {
        val init = ensureVpnInitialized()
        if (init.isFailure) {
            return Result.failure(init.exceptionOrNull() ?: OmniCoreException("VPN initialization failed"))
        }
        return call {
            nativeCore().vpnStart(mode, port, nodePayload?.trim()?.takeIf { it.isNotEmpty() })
        }
    }

    suspend fun vpnStop(): Result<NativeVpnStatus> = call { nativeCore().vpnStop() }

    suspend fun vpnStatus(): Result<NativeVpnStatus> = call { nativeCore().vpnStatus() }

    suspend fun vpnSetNodes(payload: String): Result<List<NativeVpnNode>> {
        val init = ensureVpnInitialized()
        if (init.isFailure) {
            return Result.failure(init.exceptionOrNull() ?: OmniCoreException("VPN initialization failed"))
        }
        return call { nativeCore().vpnSetNodes(payload) }
    }

    suspend fun vpnRefreshNodes(subscriptionUrl: String): Result<List<NativeVpnNode>> {
        val init = ensureVpnInitialized()
        if (init.isFailure) {
            return Result.failure(init.exceptionOrNull() ?: OmniCoreException("VPN initialization failed"))
        }
        return call { nativeCore().vpnRefreshNodes(subscriptionUrl) }
    }

    suspend fun vpnSelectFastestNode(): Result<NativeVpnNode?> {
        val init = ensureVpnInitialized()
        if (init.isFailure) {
            return Result.failure(init.exceptionOrNull() ?: OmniCoreException("VPN initialization failed"))
        }
        return call { nativeCore().vpnSelectFastestNode() }
    }

    suspend fun searchRadio(
        query: String,
        limit: UInt = DEFAULT_SEARCH_LIMIT,
    ): Result<List<NativeRadioStation>> =
        call {
            val route = currentRoute()
            nativeCore().searchRadio(query, limit, route.mode, route.socksPort)
        }

    suspend fun lastfmAuth(
        apiKey: String,
        apiSecret: String,
        username: String,
        password: String,
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().lastfmAuth(apiKey, apiSecret, username, password, route.mode, route.socksPort)
        }

    suspend fun lastfmNowPlaying(
        apiKey: String,
        apiSecret: String,
        sessionKey: String,
        artist: String,
        title: String,
        album: String?,
        durationMs: ULong,
    ): Result<Unit> =
        call {
            val route = currentRoute()
            nativeCore().lastfmNowPlaying(
                apiKey,
                apiSecret,
                sessionKey,
                artist,
                title,
                album,
                durationMs,
                route.mode,
                route.socksPort,
            )
        }

    suspend fun lastfmScrobble(
        apiKey: String,
        apiSecret: String,
        sessionKey: String,
        artist: String,
        title: String,
        album: String?,
        timestamp: Long,
        durationMs: ULong,
    ): Result<Unit> =
        call {
            val route = currentRoute()
            nativeCore().lastfmScrobble(
                apiKey,
                apiSecret,
                sessionKey,
                artist,
                title,
                album,
                timestamp,
                durationMs,
                route.mode,
                route.socksPort,
            )
        }

    suspend fun lastfmLove(
        apiKey: String,
        apiSecret: String,
        sessionKey: String,
        artist: String,
        title: String,
    ): Result<Unit> =
        call {
            val route = currentRoute()
            nativeCore().lastfmLove(apiKey, apiSecret, sessionKey, artist, title, route.mode, route.socksPort)
        }

    suspend fun lastfmSimilarJson(
        apiKey: String,
        apiSecret: String,
        artist: String,
        title: String,
        limit: UInt = DEFAULT_SEARCH_LIMIT,
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().lastfmSimilarJson(apiKey, apiSecret, artist, title, limit, route.mode, route.socksPort)
        }

    suspend fun listenbrainzValidateToken(token: String): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().listenbrainzValidateToken(token, route.mode, route.socksPort)
        }

    suspend fun listenbrainzPlayingNow(
        token: String,
        artist: String,
        title: String,
        album: String?,
        durationMs: ULong,
    ): Result<Unit> =
        call {
            val route = currentRoute()
            nativeCore().listenbrainzPlayingNow(token, artist, title, album, durationMs, route.mode, route.socksPort)
        }

    suspend fun listenbrainzScrobble(
        token: String,
        artist: String,
        title: String,
        album: String?,
        timestamp: Long,
        durationMs: ULong,
    ): Result<Unit> =
        call {
            val route = currentRoute()
            nativeCore().listenbrainzScrobble(
                token,
                artist,
                title,
                album,
                timestamp,
                durationMs,
                route.mode,
                route.socksPort,
            )
        }

    suspend fun podcastSearchJson(
        query: String,
        limit: UInt = DEFAULT_SEARCH_LIMIT,
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().podcastSearchJson(query, limit, route.mode, route.socksPort)
        }

    suspend fun podcastFetchFeedJson(feedUrl: String): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().podcastFetchFeedJson(feedUrl, route.mode, route.socksPort)
        }

    suspend fun playlistExport(
        name: String,
        tracksJson: String,
        format: String,
    ): Result<String> = call { nativeCore().playlistExport(name, tracksJson, format) }

    suspend fun radioExportM3u(stationsJson: String): Result<String> =
        call { nativeCore().radioExportM3u(stationsJson) }

    suspend fun scrobbleCleanMetadata(
        artist: String,
        title: String,
        rulesJson: String,
    ): Result<String> = call { nativeCore().scrobbleCleanMetadata(artist, title, rulesJson) }

    suspend fun listenbrainzSubmitBatchJson(
        token: String,
        listensJson: String,
    ): Result<UInt> =
        call {
            val route = currentRoute()
            nativeCore().listenbrainzSubmitBatchJson(token, listensJson, route.mode, route.socksPort)
        }

    suspend fun podcastDownloadEpisode(
        audioUrl: String,
        destPath: String,
    ): Result<ULong> =
        call {
            val route = currentRoute()
            nativeCore().podcastDownloadEpisode(audioUrl, destPath, route.mode, route.socksPort)
        }

    suspend fun podcastParseOpmlJson(xml: String): Result<String> = call { nativeCore().podcastParseOpmlJson(xml) }

    suspend fun podcastExportOpml(showsJson: String): Result<String> =
        call { nativeCore().podcastExportOpml(showsJson) }

    suspend fun fetchLyrics(
        title: String,
        artists: List<String>,
        album: String? = null,
        durationMs: ULong = 0u,
        youtubeId: String? = null,
        translateTo: String? = null,
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore()
                .fetchLyrics(
                    title,
                    artists,
                    album,
                    durationMs,
                    youtubeId,
                    translateTo,
                    route.mode,
                    route.socksPort,
                )
        }

    suspend fun searchLyrics(
        query: String,
        limit: UInt = DEFAULT_SEARCH_LIMIT,
    ): Result<List<NativeTrack>> =
        call {
            val route = currentRoute()
            nativeCore().lyricsSearch(query, limit, route.mode, route.socksPort)
        }

    suspend fun waveGenerateLocal(
        tracks: List<NativeTrack>,
        favoriteIds: List<String>,
        recentIds: List<String>,
        discoveryRatio: Float? = null,
    ): Result<NativeWavePlan> =
        call {
            nativeCore().waveGenerateLocal(tracks, favoriteIds, recentIds, discoveryRatio)
        }

    suspend fun downloadCatalogTrack(
        title: String,
        artists: List<String>,
        album: String?,
        durationMs: ULong,
        youtubeId: String?,
        outputDirectory: String,
        format: String = "auto",
        sourceHints: Map<String, String> = emptyMap(),
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore()
                .downloadCatalogTrack(
                    title,
                    artists,
                    album,
                    durationMs,
                    youtubeId,
                    outputDirectory,
                    format,
                    null,
                    route.mode,
                    route.socksPort,
                    sourceHints,
                )
        }

    suspend fun storageScan(
        root: String,
        quotaBytes: ULong,
    ): Result<String> = call { nativeCore().storageScanJson(root, quotaBytes) }

    suspend fun updaterCheck(
        repo: String,
        manifestUrl: String?,
        currentVersion: String,
        platform: String = "android",
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore()
                .updaterCheckJson(
                    repo,
                    manifestUrl,
                    currentVersion,
                    platform,
                    route.mode,
                    route.socksPort,
                )
        }

    suspend fun chordsFetchAmdm(
        query: String,
        baseUrl: String? = null,
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().chordsFetchAmdmJson(query, baseUrl, route.mode, route.socksPort)
        }

    suspend fun backupEncrypt(
        password: String,
        plaintext: String,
    ): Result<String> = call { nativeCore().backupEncrypt(password, plaintext) }

    suspend fun backupDecrypt(
        password: String,
        envelopeJson: String,
    ): Result<String> = call { nativeCore().backupDecrypt(password, envelopeJson) }

    // ---- Sprint 5-7 parity wrappers (JSON string boundary) ---------------------------------

    suspend fun analyzeTrackFile(path: String): Result<String> = call { nativeCore().analyzeTrackFileJson(path) }

    suspend fun spectrumFrame(
        path: String,
        positionMs: ULong,
        windowMs: UInt = 2048u,
        bands: UInt = 32u,
    ): Result<List<Float>> = call { nativeCore().spectrumFrame(path, positionMs, windowMs, bands) }

    suspend fun tagsReadJson(path: String): Result<String> = call { nativeCore().tagsReadJson(path) }

    suspend fun tagsWriteJson(
        path: String,
        tagsJson: String,
        coverPath: String? = null,
    ): Result<String> = call { nativeCore().tagsWriteJson(path, tagsJson, coverPath) }

    suspend fun qrEncodeJson(text: String): Result<String> = call { nativeCore().qrEncodeJson(text) }

    suspend fun qrDecodeGray(
        gray: ByteArray,
        width: UInt,
        height: UInt,
    ): Result<String> = call { nativeCore().qrDecodeGray(gray, width, height) }

    suspend fun radioFpcalcJson(path: String): Result<String> = call { nativeCore().radioFpcalcJson(path) }

    suspend fun acoustidLookupJson(
        fingerprint: String,
        durationS: UInt,
        clientKey: String,
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().acoustidLookupJson(fingerprint, durationS, clientKey, route.mode, route.socksPort)
        }

    suspend fun lanDiscover(
        timeoutMs: ULong = 1500uL,
        port: UShort = 8765u,
    ): Result<List<String>> = call { nativeCore().lanDiscover(timeoutMs, port) }

    suspend fun lanPairingGenerate(): Result<String> = call { nativeCore().lanPairingGenerate() }

    suspend fun lanPairingParse(pairingJson: String): Result<String> =
        call { nativeCore().lanPairingParse(pairingJson) }

    suspend fun lanServerStartAuthenticated(
        port: UShort,
        initialJson: String,
        pairingJson: String?,
        bindLan: Boolean = true,
        useTls: Boolean = false,
    ): Result<String> =
        call {
            nativeCore().lanServerStartAuthenticated(port, initialJson, pairingJson, bindLan, useTls)
        }

    suspend fun lanServerStop(): Result<Boolean> = call { nativeCore().lanServerStop() }

    suspend fun lanServerPairing(): Result<String?> = call { nativeCore().lanServerPairing() }

    suspend fun lanServerSetStateJson(stateJson: String): Result<Unit> =
        call { nativeCore().lanServerSetStateJson(stateJson) }

    suspend fun lanClientGetStateJson(
        addr: String,
        pairingJson: String,
    ): Result<String> = call { nativeCore().lanClientGetStateJson(addr, pairingJson) }

    suspend fun lanClientSetStateJson(
        addr: String,
        stateJson: String,
        pairingJson: String,
    ): Result<String> = call { nativeCore().lanClientSetStateJson(addr, stateJson, pairingJson) }

    suspend fun lanClientPingJson(
        addr: String,
        pairingJson: String,
    ): Result<String> = call { nativeCore().lanClientPingJson(addr, pairingJson) }

    suspend fun syncDeriveKeysJson(
        username: String,
        password: String,
    ): Result<String> = call { nativeCore().syncDeriveKeysJson(username, password) }

    suspend fun syncEncryptSnapshotJson(
        keyHex: String,
        documentsJson: String,
        deviceId: String,
    ): Result<String> = call { nativeCore().syncEncryptSnapshotJson(keyHex, documentsJson, deviceId) }

    suspend fun syncDecryptSnapshotJson(
        keyHex: String,
        snapshotJson: String,
    ): Result<String> = call { nativeCore().syncDecryptSnapshotJson(keyHex, snapshotJson) }

    suspend fun syncMergeDocumentsJson(
        localJson: String,
        remoteJson: String,
    ): Result<String> = call { nativeCore().syncMergeDocumentsJson(localJson, remoteJson) }

    suspend fun syncRegister(
        serverUrl: String,
        username: String,
        password: String,
    ): Result<Unit> =
        call {
            val route = currentRoute()
            nativeCore().syncRegister(serverUrl, username, password, route.mode, route.socksPort)
        }

    suspend fun syncLoginJson(
        serverUrl: String,
        username: String,
        password: String,
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().syncLoginJson(serverUrl, username, password, route.mode, route.socksPort)
        }

    suspend fun syncPushJson(
        sessionJson: String,
        snapshotJson: String,
    ): Result<Unit> =
        call {
            val route = currentRoute()
            nativeCore().syncPushJson(sessionJson, snapshotJson, route.mode, route.socksPort)
        }

    suspend fun syncPullJson(sessionJson: String): Result<String?> =
        call {
            val route = currentRoute()
            nativeCore().syncPullJson(sessionJson, route.mode, route.socksPort)
        }

    suspend fun syncLogoutJson(sessionJson: String): Result<Unit> =
        call {
            val route = currentRoute()
            nativeCore().syncLogoutJson(sessionJson, route.mode, route.socksPort)
        }

    // ---- TLS-pinned sync (system / pinned / self_signed SPKI pin) ---------------------------

    suspend fun syncRegisterTls(
        serverUrl: String,
        username: String,
        password: String,
        tlsMode: String = TLS_MODE_SYSTEM,
        tlsPinSha256: String? = null,
    ): Result<Unit> =
        call {
            val route = currentRoute()
            nativeCore().syncRegisterTls(
                serverUrl,
                username,
                password,
                tlsMode,
                tlsPinSha256?.trim()?.takeIf { it.isNotEmpty() },
                route.mode,
                route.socksPort,
            )
        }

    suspend fun syncLoginJsonTls(
        serverUrl: String,
        username: String,
        password: String,
        tlsMode: String = TLS_MODE_SYSTEM,
        tlsPinSha256: String? = null,
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().syncLoginJsonTls(
                serverUrl,
                username,
                password,
                tlsMode,
                tlsPinSha256?.trim()?.takeIf { it.isNotEmpty() },
                route.mode,
                route.socksPort,
            )
        }

    suspend fun syncPushJsonTls(
        sessionJson: String,
        snapshotJson: String,
        tlsMode: String = TLS_MODE_SYSTEM,
        tlsPinSha256: String? = null,
    ): Result<Unit> =
        call {
            val route = currentRoute()
            nativeCore().syncPushJsonTls(
                sessionJson,
                snapshotJson,
                tlsMode,
                tlsPinSha256?.trim()?.takeIf { it.isNotEmpty() },
                route.mode,
                route.socksPort,
            )
        }

    suspend fun syncPullJsonTls(
        sessionJson: String,
        tlsMode: String = TLS_MODE_SYSTEM,
        tlsPinSha256: String? = null,
    ): Result<String?> =
        call {
            val route = currentRoute()
            nativeCore().syncPullJsonTls(
                sessionJson,
                tlsMode,
                tlsPinSha256?.trim()?.takeIf { it.isNotEmpty() },
                route.mode,
                route.socksPort,
            )
        }

    suspend fun syncLogoutJsonTls(
        sessionJson: String,
        tlsMode: String = TLS_MODE_SYSTEM,
        tlsPinSha256: String? = null,
    ): Result<Unit> =
        call {
            val route = currentRoute()
            nativeCore().syncLogoutJsonTls(
                sessionJson,
                tlsMode,
                tlsPinSha256?.trim()?.takeIf { it.isNotEmpty() },
                route.mode,
                route.socksPort,
            )
        }

    suspend fun syncProbeTls(
        serverUrl: String,
        tlsMode: String = TLS_MODE_SYSTEM,
        tlsPinSha256: String? = null,
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().syncProbeTls(
                serverUrl,
                tlsMode,
                tlsPinSha256?.trim()?.takeIf { it.isNotEmpty() },
                route.mode,
                route.socksPort,
            )
        }

    suspend fun syncSpkiFingerprintPem(pem: String): Result<String> = call { nativeCore().syncSpkiFingerprintPem(pem) }

    suspend fun opensubsonicSearchJson(
        baseUrl: String,
        username: String,
        password: String,
        query: String,
        limit: UInt = 50u,
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().opensubsonicSearchJson(
                baseUrl,
                username,
                password,
                query,
                limit,
                route.mode,
                route.socksPort,
            )
        }

    suspend fun opensubsonicAlbumJson(
        baseUrl: String,
        username: String,
        password: String,
        albumId: String,
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().opensubsonicAlbumJson(
                baseUrl,
                username,
                password,
                albumId,
                route.mode,
                route.socksPort,
            )
        }

    suspend fun searchCatalog(
        query: String,
        limit: UInt = DEFAULT_SEARCH_LIMIT,
    ): Result<NativeCatalogResult> =
        call {
            val route = currentRoute()
            nativeCore().searchCatalog(query, limit, route.mode, route.socksPort)
        }

    // ---- Built-in full-track sources (Deezer ARL, Qobuz, Monochrome) -----------------------

    suspend fun sourcesConfigure(
        qobuzToken: String,
        qobuzEmail: String,
        qobuzAppId: String,
        qobuzAppSecret: String,
        monochromeSession: String,
        monochromeServersJson: String,
        deezerArl: String,
    ): Result<String> =
        call {
            nativeCore().sourcesConfigure(
                qobuzToken,
                qobuzEmail,
                qobuzAppId,
                qobuzAppSecret,
                monochromeSession,
                monochromeServersJson,
                deezerArl,
            )
        }

    suspend fun sourcesStatusJson(): Result<String> = call { nativeCore().sourcesStatusJson() }

    suspend fun deezerLogin(
        arl: String,
        mode: String,
        socksPort: UShort?,
    ): Result<String> = call { nativeCore().deezerLogin(arl, mode, socksPort) }

    suspend fun deezerLogout(): Result<String> = call { nativeCore().deezerLogout() }

    suspend fun qobuzLogin(
        email: String,
        password: String,
        mode: String,
        socksPort: UShort?,
    ): Result<String> = call { nativeCore().qobuzLogin(email, password, mode, socksPort) }

    suspend fun qobuzLoginToken(
        token: String,
        mode: String,
        socksPort: UShort?,
    ): Result<String> = call { nativeCore().qobuzLoginToken(token, mode, socksPort) }

    suspend fun qobuzLogout(): Result<String> = call { nativeCore().qobuzLogout() }

    suspend fun deezerFlowTracksJson(
        limit: UInt = 25u,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            val route = currentRoute()
            val cleanMode = mode.trim()
            nativeCore().deezerFlowTracksJson(
                limit,
                cleanMode.ifEmpty { route.mode },
                if (cleanMode.isEmpty()) route.socksPort else socksPort,
            )
        }

    suspend fun catalogChartsJson(
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            val route = currentRoute()
            val cleanMode = mode.trim()
            nativeCore().catalogChartsJson(
                cleanMode.ifEmpty { route.mode },
                if (cleanMode.isEmpty()) route.socksPort else socksPort,
            )
        }

    suspend fun storagePruneLru(
        root: String,
        quotaBytes: ULong,
    ): Result<List<String>> = call { nativeCore().storagePruneLru(root, quotaBytes) }

    suspend fun storageCompressFlac(
        sourcePath: String,
        outputDir: String,
    ): Result<String> = call { nativeCore().storageCompressFlac(sourcePath, outputDir) }

    suspend fun libraryAuditJson(tracksJson: String): Result<String> =
        call { nativeCore().libraryAuditJson(tracksJson) }

    suspend fun ringtoneWaveform(
        path: String,
        points: UInt = 256u,
    ): Result<List<Float>> = call { nativeCore().ringtoneWaveform(path, points) }

    suspend fun ringtoneCutWav(
        sourcePath: String,
        outputPath: String,
        startMs: ULong,
        endMs: ULong,
        fadeInMs: ULong,
        fadeOutMs: ULong,
    ): Result<ULong> =
        call {
            nativeCore().ringtoneCutWav(sourcePath, outputPath, startMs, endMs, fadeInMs, fadeOutMs)
        }

    suspend fun importParseJson(
        input: String,
        sourceHint: String? = null,
    ): Result<String> = call { nativeCore().importParseJson(input, sourceHint) }

    suspend fun importMatchJson(
        parsedJson: String,
        limit: UInt = 10u,
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().importMatchJson(parsedJson, route.mode, route.socksPort, limit)
        }

    suspend fun updaterDownloadJson(
        url: String,
        expectedSha256: String,
        destPath: String,
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().updaterDownloadJson(url, expectedSha256, destPath, route.mode, route.socksPort)
        }

    suspend fun updaterPrepareWindows(
        zipPath: String,
        installDir: String,
        scriptPath: String,
    ): Result<String> = call { nativeCore().updaterPrepareWindows(zipPath, installDir, scriptPath) }

    suspend fun vpnFetchSubscription(subscriptionUrl: String): Result<String> =
        call { nativeCore().vpnFetchSubscription(subscriptionUrl) }

    suspend fun buildDspFilter(configJson: String): Result<String> = call { nativeCore().buildDspFilter(configJson) }

    suspend fun dspDefaultConfigJson(): Result<String> = call { nativeCore().dspDefaultConfigJson() }

    suspend fun dspBuildPropertiesJson(configJson: String): Result<List<String>> =
        call { nativeCore().dspBuildPropertiesJson(configJson) }

    suspend fun autoeqSearch(
        query: String,
        limit: UInt = 20u,
    ): Result<List<NativeAutoEqModel>> = call { nativeCore().autoeqSearch(query, limit) }

    suspend fun autoeqFetchProfileJson(modelId: String): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().autoeqFetchProfileJson(modelId, route.mode, route.socksPort)
        }

    suspend fun autoeqParseProfileJson(
        modelId: String,
        text: String,
    ): Result<String> = call { nativeCore().autoeqParseProfileJson(modelId, text) }

    suspend fun chordsParseJson(
        input: String,
        source: String = "plain",
    ): Result<String> = call { nativeCore().chordsParseJson(input, source) }

    suspend fun chordsTransposeJson(
        sheetJson: String,
        semitones: Int,
    ): Result<String> = call { nativeCore().chordsTransposeJson(sheetJson, semitones) }

    suspend fun lyricsParseLrcJson(text: String): Result<String> = call { nativeCore().lyricsParseLrcJson(text) }

    suspend fun radioParseIcyJson(
        raw: String,
        stationName: String? = null,
    ): Result<String> = call { nativeCore().radioParseIcyJson(raw, stationName) }

    suspend fun radioParsePlaylist(
        content: String,
        baseUrl: String? = null,
    ): Result<String> = call { nativeCore().radioParsePlaylist(content, baseUrl) }

    suspend fun radioResolvePlaylist(
        url: String,
        regionRoute: String = "Auto",
    ): Result<String> =
        call {
            val route = currentRoute()
            nativeCore().radioResolvePlaylist(url, regionRoute, route.mode, route.socksPort)
        }

    suspend fun radioRecordingStart(
        stationId: String,
        outputDirectory: String,
        streamUrl: String,
        stationName: String?,
        regionRoute: String = "Auto",
        splitByTrack: Boolean = false,
    ): Result<Unit> =
        call {
            val route = currentRoute()
            nativeCore().radioRecordingStart(
                stationId,
                outputDirectory,
                streamUrl,
                stationName,
                regionRoute,
                route.mode,
                route.socksPort,
                splitByTrack,
            )
        }

    suspend fun radioRecordingStatusJson(stationId: String): Result<String> =
        call { nativeCore().radioRecordingStatusJson(stationId) }

    suspend fun radioRecordingStop(stationId: String): Result<String> =
        call { nativeCore().radioRecordingStop(stationId) }

    // ---- 1.0.0 parity: Deezer Flow tuners/library, accounts, charts providers, RSS, mic --------

    /**
     * Runs [block] with the explicit route when [mode] is non-blank, otherwise with the route of
     * the current VPN state (mode + loopback SOCKS port).
     */
    private fun <T> withRoute(
        mode: String,
        socksPort: UShort?,
        block: (String, UShort?) -> T,
    ): T {
        val cleanMode = mode.trim()
        if (cleanMode.isNotEmpty()) return block(cleanMode, socksPort)
        val route = currentRoute()
        return block(route.mode, route.socksPort)
    }

    suspend fun deezerFlowTunersJson(
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().deezerFlowTunersJson(routeMode, routePort)
            }
        }

    suspend fun deezerFlowTracksWithTunerJson(
        limit: UInt = 25u,
        tuner: String? = null,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().deezerFlowTracksWithTunerJson(
                    limit,
                    tuner?.trim()?.takeIf { it.isNotEmpty() },
                    routeMode,
                    routePort,
                )
            }
        }

    suspend fun deezerFetchFavoritesJson(
        limit: UInt = DEFAULT_LIBRARY_LIMIT,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().deezerFetchFavoritesJson(limit, routeMode, routePort)
            }
        }

    suspend fun deezerFetchPlaylistsJson(
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().deezerFetchPlaylistsJson(routeMode, routePort)
            }
        }

    suspend fun deezerFetchPlaylistTracksJson(
        playlistId: String,
        limit: UInt = DEFAULT_LIBRARY_LIMIT,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().deezerFetchPlaylistTracksJson(playlistId, limit, routeMode, routePort)
            }
        }

    suspend fun deezerSetFavorite(
        trackId: String,
        liked: Boolean,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<Unit> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().deezerSetFavorite(trackId, liked, routeMode, routePort)
            }
        }

    suspend fun deezerCreatePlaylist(
        title: String,
        trackIds: List<String> = emptyList(),
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().deezerCreatePlaylist(title, trackIds, routeMode, routePort)
            }
        }

    suspend fun deezerAddToPlaylist(
        playlistId: String,
        trackIds: List<String>,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<Unit> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().deezerAddToPlaylist(playlistId, trackIds, routeMode, routePort)
            }
        }

    suspend fun deezerRemoveFromPlaylist(
        playlistId: String,
        trackIds: List<String>,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<Unit> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().deezerRemoveFromPlaylist(playlistId, trackIds, routeMode, routePort)
            }
        }

    suspend fun deezerLogListen(
        trackId: String,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<Unit> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().deezerLogListen(trackId, routeMode, routePort)
            }
        }

    suspend fun accountsConfigure(
        spotifySpDc: String,
        spotifySpKey: String = "",
        youtubeCookie: String = "",
    ): Result<String> = call { nativeCore().accountsConfigure(spotifySpDc, spotifySpKey, youtubeCookie) }

    suspend fun accountsStatusJson(): Result<String> = call { nativeCore().accountsStatusJson() }

    /** Parsed Spotify/YouTube account status (configured flags, cached profile, last error). */
    internal suspend fun accountsStatus(): Result<AccountsStatus> =
        accountsStatusJson().fold(
            onSuccess = { raw -> Result.success(parseAccountsStatus(raw)) },
            onFailure = { error -> Result.failure(error) },
        )

    suspend fun spotifyLogin(
        spDc: String,
        spKey: String = "",
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().spotifyLogin(spDc, spKey, routeMode, routePort)
            }
        }

    suspend fun spotifyLogout(): Result<String> = call { nativeCore().spotifyLogout() }

    suspend fun spotifyProfile(
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().spotifyProfile(routeMode, routePort)
            }
        }

    suspend fun spotifySavedTracksJson(
        limit: UInt = DEFAULT_LIBRARY_LIMIT,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().spotifySavedTracksJson(limit, routeMode, routePort)
            }
        }

    suspend fun spotifyPlaylistsJson(
        limit: UInt = DEFAULT_LIBRARY_LIMIT,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().spotifyPlaylistsJson(limit, routeMode, routePort)
            }
        }

    suspend fun spotifyPlaylistTracksJson(
        playlistId: String,
        limit: UInt = DEFAULT_LIBRARY_LIMIT,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().spotifyPlaylistTracksJson(playlistId, limit, routeMode, routePort)
            }
        }

    suspend fun spotifyRecommendationsJson(
        seedTracks: List<String>,
        seedArtists: List<String> = emptyList(),
        limit: UInt = DEFAULT_SEARCH_LIMIT,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().spotifyRecommendationsJson(
                    seedTracks,
                    seedArtists,
                    limit,
                    routeMode,
                    routePort,
                )
            }
        }

    suspend fun spotifyCanvasUrl(
        trackId: String,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String?> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().spotifyCanvasUrl(trackId, routeMode, routePort)
            }
        }

    suspend fun spotifyLyricsJson(
        trackId: String,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String?> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().spotifyLyricsJson(trackId, routeMode, routePort)
            }
        }

    suspend fun spotifySetSaved(
        trackId: String,
        saved: Boolean,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<Unit> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().spotifySetSaved(trackId, saved, routeMode, routePort)
            }
        }

    suspend fun youtubeLogin(
        cookie: String,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().youtubeLogin(cookie, routeMode, routePort)
            }
        }

    suspend fun youtubeLogout(): Result<String> = call { nativeCore().youtubeLogout() }

    suspend fun youtubeProfile(
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().youtubeProfile(routeMode, routePort)
            }
        }

    suspend fun youtubeLikedSongsJson(
        limit: UInt = DEFAULT_LIBRARY_LIMIT,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().youtubeLikedSongsJson(limit, routeMode, routePort)
            }
        }

    suspend fun youtubePlaylistsJson(
        limit: UInt = DEFAULT_LIBRARY_LIMIT,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().youtubePlaylistsJson(limit, routeMode, routePort)
            }
        }

    suspend fun youtubePlaylistTracksJson(
        playlistId: String,
        limit: UInt = DEFAULT_LIBRARY_LIMIT,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().youtubePlaylistTracksJson(playlistId, limit, routeMode, routePort)
            }
        }

    suspend fun youtubeHistoryJson(
        limit: UInt = DEFAULT_LIBRARY_LIMIT,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().youtubeHistoryJson(limit, routeMode, routePort)
            }
        }

    suspend fun youtubeSetLiked(
        videoId: String,
        liked: Boolean,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<Unit> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().youtubeSetLiked(videoId, liked, routeMode, routePort)
            }
        }

    suspend fun youtubeRssFetchJson(
        input: String,
        limit: UInt = 25u,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().youtubeRssFetchJson(input, limit, routeMode, routePort)
            }
        }

    suspend fun importServicePlaylistJson(
        input: String,
        limit: UInt = DEFAULT_LIBRARY_LIMIT,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().importServicePlaylistJson(input, limit, routeMode, routePort)
            }
        }

    suspend fun detectServiceLinkJson(input: String): Result<String?> =
        call { nativeCore().detectServiceLinkJson(input) }

    suspend fun catalogChartsProviderJson(
        provider: String,
        country: String? = null,
        mode: String = "",
        socksPort: UShort? = null,
    ): Result<String> =
        call {
            withRoute(mode, socksPort) { routeMode, routePort ->
                nativeCore().catalogChartsProviderJson(
                    provider,
                    country?.trim()?.takeIf { it.isNotEmpty() },
                    routeMode,
                    routePort,
                )
            }
        }

    suspend fun micFingerprintPcm(
        pcmLeBytes: ByteArray,
        sampleRate: UInt = MIC_SAMPLE_RATE,
    ): Result<String> = call { nativeCore().micFingerprintPcmJson(pcmLeBytes, sampleRate) }

    private suspend fun <T> call(block: () -> T): Result<T> =
        withContext(Dispatchers.IO) {
            try {
                Result.success(block())
            } catch (e: CancellationException) {
                throw e
            } catch (t: Throwable) {
                Result.failure(wrapError(t))
            }
        }

    private fun wrapError(t: Throwable): Throwable {
        if (t is OmniCoreException) return t
        val cause = if (t is ExecutionException) t.cause ?: t else t
        val message =
            cause.message?.removePrefix("message=")?.takeIf { it.isNotBlank() }
                ?: cause.javaClass.simpleName.ifBlank { "native core error" }
        return OmniCoreException(message, cause)
    }

    companion object {
        const val SINGBOX_LIBRARY = "libsingbox.so"
        const val DEFAULT_VPN_PORT_NUMBER = 10808
        val DEFAULT_VPN_PORT: UShort = DEFAULT_VPN_PORT_NUMBER.toUShort()
        const val DEFAULT_SEARCH_LIMIT: UInt = 20u

        /** Library/account listing page size requested from the Rust core (clamped to 1..=1000). */
        const val DEFAULT_LIBRARY_LIMIT: UInt = 200u

        /** Microphone capture parameters required by the Chromaprint PCM fingerprint. */
        const val MIC_SAMPLE_RATE: UInt = 44_100u
        const val MIC_MAX_SECONDS: Int = 10

        const val VPN_MODE_AUTO = "auto"
        const val VPN_MODE_VPN_ONLY = "vpn_only"
        const val VPN_MODE_DIRECT_ONLY = "direct_only"
        const val VPN_STATE_STOPPED = "stopped"
        const val VPN_STATE_STARTING = "starting"
        const val VPN_STATE_RUNNING = "running"
        const val VPN_STATE_ERROR = "error"

        const val TLS_MODE_SYSTEM = "system"
        const val TLS_MODE_PINNED = "pinned"
        const val TLS_MODE_SELF_SIGNED = "self_signed"

        @Volatile
        private var instance: OmniCore? = null

        fun get(context: Context): OmniCore {
            instance?.let { return it }
            synchronized(this) {
                instance?.let { return it }
                return OmniCore(context.applicationContext).also { instance = it }
            }
        }
    }
}
