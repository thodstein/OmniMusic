package dev.thodstein.omnimusic.native

import android.content.Context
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
        val running = status.state == VPN_STATE_RUNNING && status.proxyPort != 0.toUShort()
        return if (running) {
            Route(VPN_MODE_AUTO, status.proxyPort)
        } else {
            // Without a running sidecar the core must not require a SOCKS port.
            Route(VPN_MODE_DIRECT_ONLY, null)
        }
    }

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

        const val VPN_MODE_AUTO = "auto"
        const val VPN_MODE_DIRECT_ONLY = "direct_only"
        const val VPN_STATE_STOPPED = "stopped"
        const val VPN_STATE_STARTING = "starting"
        const val VPN_STATE_RUNNING = "running"
        const val VPN_STATE_ERROR = "error"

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
