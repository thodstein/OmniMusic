package dev.thodstein.omnimusic.native

import java.net.URI

/** Loopback HTTP proxy endpoint exposed by the in-app sing-box sidecar. */
internal data class PlaybackProxy(
    val host: String,
    val port: Int,
)

/**
 * Playback route derived from the current VPN status.
 *
 * [mode] / [socksPort] are forwarded to the Rust core for resolution calls; [httpProxy] is used
 * to route ExoPlayer HTTP traffic through the same loopback mixed proxy. When [mode] is
 * [PlaybackRouteResolver.VPN_MODE_VPN_ONLY] playback requires a running proxy.
 */
internal data class PlaybackRoute(
    val mode: String,
    val socksPort: UShort?,
    val httpProxy: PlaybackProxy?,
) {
    val proxyRunning: Boolean get() = httpProxy != null

    val requiresVpnProxy: Boolean
        get() = mode == PlaybackRouteResolver.VPN_MODE_VPN_ONLY && httpProxy == null
}

internal object PlaybackRouteResolver {
    const val VPN_MODE_AUTO = "auto"
    const val VPN_MODE_VPN_ONLY = "vpn_only"
    const val VPN_MODE_DIRECT_ONLY = "direct_only"

    const val VPN_STATE_RUNNING = "running"

    const val LOOPBACK_HOST = "127.0.0.1"

    /**
     * Maps the VPN status to a playback route.
     *
     * - A running sidecar always exposes `127.0.0.1:<proxyPort>` as the ExoPlayer HTTP proxy.
     * - `vpn_only` is forwarded when the user selected it (either through the persisted toggle
     *   or the mode reported by the running engine); otherwise the Rust mode is `auto` while
     *   the proxy is running and `direct_only` when it is not.
     * - Only loopback proxy hosts are accepted; any other host is ignored (the sidecar is
     *   strictly local).
     */
    fun resolve(
        vpnState: String,
        vpnRequestedMode: String?,
        proxyHost: String?,
        proxyPort: Int,
        vpnOnlySelected: Boolean = false,
    ): PlaybackRoute {
        val running = vpnState == VPN_STATE_RUNNING && proxyPort in 1..65535
        val vpnOnly = vpnOnlySelected || vpnRequestedMode == VPN_MODE_VPN_ONLY
        // The sidecar only ever listens on loopback; ignore any other reported host.
        val loopbackHost = LOOPBACK_HOST
        val mode =
            when {
                vpnOnly -> VPN_MODE_VPN_ONLY
                running -> VPN_MODE_AUTO
                else -> VPN_MODE_DIRECT_ONLY
            }
        val socksPort = if (running) proxyPort.toUShort() else null
        val proxy = if (running) PlaybackProxy(loopbackHost, proxyPort) else null
        return PlaybackRoute(mode = mode, socksPort = socksPort, httpProxy = proxy)
    }
}

/** Pure helpers for stream URL handling, headers and expiry decisions. */
internal object PlaybackRequestBuilder {
    const val EXTRA_EXPIRES_AT_MS = "dev.thodstein.omnimusic.native.extra.EXPIRES_AT_MS"

    private const val DEFAULT_EXPIRY_SAFETY_MARGIN_MS = 60_000L

    fun isRemoteHttpUri(uri: String?): Boolean {
        val trimmed = uri?.trim().orEmpty()
        return trimmed.startsWith("http://", ignoreCase = true) ||
            trimmed.startsWith("https://", ignoreCase = true)
    }

    fun isLocalFileUri(uri: String?): Boolean = LocalUriPolicy.isLocalFileUri(uri)

    fun isContentUri(uri: String?): Boolean = LocalUriPolicy.isContentUri(uri)

    /** True for `.m3u`, `.m3u8` and `.pls` playlist URLs, including query/hash variations. */
    fun isPlaylistUrl(url: String?): Boolean {
        val trimmed = url?.trim().orEmpty()
        if (trimmed.isEmpty()) return false
        val lower = trimmed.lowercase()
        val parsed = runCatching { URI(trimmed) }.getOrNull()
        val path =
            (parsed?.path ?: lower.substringBefore('?').substringBefore('#'))
                .lowercase()
        if (path.endsWith(".m3u") || path.endsWith(".m3u8") || path.endsWith(".pls")) return true
        val query =
            parsed?.query?.lowercase()
                ?: lower.substringAfter('?', "").substringBefore('#')
        if (query.isEmpty()) return false
        return query.contains("m3u") || query.contains("pls") || query.contains("playlist")
    }

    /**
     * Returns true when a stream URL with a known expiry must be refreshed. Missing expiry means
     * no known staleness (direct radio/podcast URLs) and therefore `false`.
     */
    fun isExpired(
        expiresAtMs: Long?,
        nowMs: Long,
        safetyMarginMs: Long = DEFAULT_EXPIRY_SAFETY_MARGIN_MS,
    ): Boolean {
        if (expiresAtMs == null) return false
        val margin = safetyMarginMs.coerceAtLeast(0L)
        return nowMs + margin >= expiresAtMs
    }

    /**
     * Merges existing request headers with item headers and a fallback User-Agent.
     *
     * Per-item headers win over existing ones and over the default User-Agent; the default
     * User-Agent is only added when neither map supplies one (case-insensitive).
     */
    fun mergeHeaders(
        itemHeaders: Map<String, String>,
        existingHeaders: Map<String, String> = emptyMap(),
        defaultUserAgent: String? = null,
    ): Map<String, String> {
        val merged = LinkedHashMap<String, String>()
        existingHeaders.forEach { (key, value) ->
            if (key.isNotBlank() && value.isNotBlank()) merged[key] = value
        }
        itemHeaders.forEach { (key, value) ->
            if (key.isNotBlank() && value.isNotBlank()) {
                // Replace any existing header with the same name ignoring case.
                merged.keys.firstOrNull { it.equals(key, ignoreCase = true) }?.let { merged.remove(it) }
                merged[key] = value
            }
        }
        val hasUserAgent = merged.keys.any { it.equals("User-Agent", ignoreCase = true) }
        if (!hasUserAgent && !defaultUserAgent.isNullOrBlank()) {
            merged["User-Agent"] = defaultUserAgent
        }
        return merged
    }
}

/** Local/file URI classification kept free of Android framework classes for JVM tests. */
internal object LocalUriPolicy {
    fun isLocalFileUri(uri: String?): Boolean = filePath(uri) != null

    fun isContentUri(uri: String?): Boolean {
        val trimmed = uri?.trim().orEmpty()
        return trimmed.startsWith("content://", ignoreCase = true)
    }

    /** File path for `file://` URIs; `null` for every other scheme (including http/https). */
    fun localPathFromFileUri(uri: String?): String? = filePath(uri)

    private fun filePath(uri: String?): String? {
        val trimmed = uri?.trim().orEmpty()
        if (trimmed.isEmpty()) return null
        if (!trimmed.startsWith("file://", ignoreCase = true)) return null
        val parsed = runCatching { URI(trimmed) }.getOrNull()
        val raw =
            parsed?.path
                ?: trimmed
                    .substringAfter("file://", "")
                    .substringAfter("localhost", "")
                    .takeIf { it.startsWith("/") || it.startsWith("~") }
                ?: return null
        val path = raw.trim()
        if (path.isEmpty()) return null
        return if (path.startsWith("/")) path else "/$path"
    }
}

/**
 * Bounded in-memory map of stream headers keyed by URL.
 *
 * Headers (for example the InnerTube User-Agent bound to a signed googlevideo URL) are
 * transient: they are never persisted or logged and only live for the last [maxEntries]
 * resolved URLs.
 */
internal class StreamHeaderRegistry(
    private val maxEntries: Int = DEFAULT_MAX_ENTRIES,
) {
    private val entries = LinkedHashMap<String, Map<String, String>>(16, 0.75f, true)

    @Synchronized
    fun remember(
        url: String,
        headers: Map<String, String>,
    ): Boolean {
        val key = url.trim()
        if (key.isEmpty() || headers.isEmpty()) return false
        val sanitized =
            LinkedHashMap<String, String>().apply {
                headers.forEach { (name, value) ->
                    if (name.isNotBlank() && value.isNotBlank()) put(name.trim(), value.trim())
                }
            }
        if (sanitized.isEmpty()) return false
        entries.remove(key)
        entries[key] = sanitized
        while (entries.size > maxEntries) {
            val iterator = entries.entries.iterator()
            if (!iterator.hasNext()) break
            iterator.next()
            iterator.remove()
        }
        return true
    }

    @Synchronized
    fun headersFor(url: String): Map<String, String> = entries[url.trim()] ?: emptyMap()

    @Synchronized
    fun clear() {
        entries.clear()
    }

    @Synchronized
    fun size(): Int = entries.size

    companion object {
        const val DEFAULT_MAX_ENTRIES = 64
    }
}
