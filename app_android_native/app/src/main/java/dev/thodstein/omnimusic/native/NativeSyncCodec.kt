package dev.thodstein.omnimusic.native

import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * Pure JSON/formatting helpers for the native TLS sync and LAN Handoff UI.
 *
 * Every JSON shape mirrors the Rust contracts in `core_models`/`sync_engine`:
 * - `sync_engine::TlsPeerInfo` (`spki_sha256_hex`, `subject`, `issuer`, `not_before_ms`, ...)
 * - `core_models::LanPlaybackState` (snake_case fields, `CanonicalTrack` inside `track`)
 * - `core_models::ClockSync` (`rtt_ms`, `offset_ms`, `server_time_ms`)
 * - LAN pairing (`peerId`, `lanToken`, optional `certFingerprint`)
 */
internal object SyncTlsMode {
    const val SYSTEM = "system"
    const val PINNED = "pinned"
    const val SELF_SIGNED = "self_signed"

    val ALL: List<String> = listOf(SYSTEM, PINNED, SELF_SIGNED)

    /** Canonicalizes a persisted/typed mode; unknown values fall back to system trust roots. */
    fun normalize(raw: String?): String =
        when (raw?.trim()?.lowercase(Locale.US)) {
            PINNED -> PINNED
            "self-signed", SELF_SIGNED -> SELF_SIGNED
            else -> SYSTEM
        }

    /** True when the mode verifies an explicit SHA-256 SPKI pin instead of system roots. */
    fun requiresPin(mode: String?): Boolean = normalize(mode) != SYSTEM

    fun label(mode: String?): String =
        when (normalize(mode)) {
            PINNED -> "Pinned"
            SELF_SIGNED -> "Self-signed"
            else -> "System"
        }
}

internal data class TlsProbeInfo(
    val spkiSha256Hex: String,
    val subject: String,
    val issuer: String,
    val notBeforeMs: Long,
    val notAfterMs: Long,
)

internal sealed class TlsProbeOutcome {
    /** Plain HTTP or `system` mode: the pinned handshake probe is not applicable. */
    object NotApplicable : TlsProbeOutcome()

    data class Peer(
        val info: TlsProbeInfo,
    ) : TlsProbeOutcome()

    /** The core returned an unexpected payload; shown verbatim so the error stays visible. */
    data class Invalid(
        val raw: String,
    ) : TlsProbeOutcome()
}

internal fun parseTlsProbe(raw: String): TlsProbeOutcome {
    val trimmed = raw.trim()
    if (trimmed.isEmpty() || trimmed == "none") return TlsProbeOutcome.NotApplicable
    val obj =
        try {
            JSONObject(trimmed)
        } catch (_: Exception) {
            return TlsProbeOutcome.Invalid(trimmed)
        }
    val fingerprint = obj.optString("spki_sha256_hex").trim()
    if (fingerprint.isEmpty()) return TlsProbeOutcome.Invalid(trimmed)
    return TlsProbeOutcome.Peer(
        TlsProbeInfo(
            spkiSha256Hex = fingerprint,
            subject = obj.optString("subject").trim(),
            issuer = obj.optString("issuer").trim(),
            notBeforeMs = obj.optLong("not_before_ms", 0L),
            notAfterMs = obj.optLong("not_after_ms", 0L),
        ),
    )
}

/** Formats a Unix millisecond timestamp as UTC `yyyy-MM-dd HH:mmZ` (or an em dash when unset). */
internal fun formatTlsTimestamp(ms: Long): String {
    if (ms <= 0L) return "—"
    val format = SimpleDateFormat("yyyy-MM-dd HH:mm'Z'", Locale.US)
    format.timeZone = TimeZone.getTimeZone("UTC")
    return format.format(Date(ms))
}

internal const val LAN_DEFAULT_PORT = 8765

internal data class LanServerStart(
    val addr: String,
    val pairing: String,
)

/** Parses `{addr, pairing}` returned by `lanServerStartAuthenticated`; `pairing` stays raw JSON. */
internal fun parseLanServerStart(json: String): LanServerStart? {
    val obj =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            return null
        }
    val addr = obj.optString("addr").trim()
    val pairing = obj.optString("pairing").trim()
    if (addr.isEmpty() || pairing.isEmpty()) return null
    return LanServerStart(addr = addr, pairing = pairing)
}

/**
 * Removes `certFingerprint` from a stored pairing so it can be reused by a non-TLS server
 * (the Rust server rejects a pairing that carries a fingerprint without a TLS identity).
 */
internal fun stripLanCertFingerprint(pairingJson: String): String? {
    val obj =
        try {
            JSONObject(pairingJson)
        } catch (_: Exception) {
            return null
        }
    obj.remove("certFingerprint")
    val peerId = obj.optString("peerId").trim()
    val token = obj.optString("lanToken").trim()
    if (peerId.isEmpty() || token.isEmpty()) return null
    return obj.toString()
}

/**
 * Chooses the pairing JSON passed to `lanServerStartAuthenticated` when starting/restarting the
 * server. TLS restarts reuse the stored pairing (Rust stamps the fresh certificate fingerprint);
 * plain servers must not receive a pairing carrying a TLS fingerprint.
 */
internal fun lanServerPairingForStart(
    storedPairingJson: String?,
    useTls: Boolean,
): String? =
    when {
        storedPairingJson == null -> null
        useTls -> storedPairingJson
        else -> stripLanCertFingerprint(storedPairingJson)
    }

/**
 * Builds a `core_models::LanPlaybackState` JSON document. `CanonicalTrack` carries all required
 * non-optional fields (`id`, `title`, `artists`, `duration_ms`, `is_explicit`,
 * `has_clean_version`, `cache_status`, `added_at_ms`, `source_hints`) so serde accepts it.
 */
internal fun buildLanPlaybackStateJson(
    title: String?,
    artist: String?,
    isPlaying: Boolean,
    positionMs: Long,
    hostName: String,
    updatedAtMs: Long,
    jamMode: Boolean = false,
): String {
    val cleanTitle = title?.trim().orEmpty()
    val cleanArtist = artist?.trim().orEmpty()
    val state = JSONObject()
    if (cleanTitle.isEmpty()) {
        state.put("track_id", JSONObject.NULL)
        state.put("track", JSONObject.NULL)
    } else {
        val trackId = "android:" + Integer.toHexString("$cleanArtist|$cleanTitle".hashCode())
        val artists = JSONArray()
        cleanArtist
            .split(",")
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .forEach { artists.put(it) }
        if (artists.length() == 0) artists.put("Unknown artist")
        val track =
            JSONObject().apply {
                put("id", trackId)
                put("title", cleanTitle)
                put("artists", artists)
                put("album", JSONObject.NULL)
                put("year", JSONObject.NULL)
                put("track_number", JSONObject.NULL)
                put("duration_ms", 0L)
                put("isrc", JSONObject.NULL)
                put("is_explicit", false)
                put("has_clean_version", false)
                put("cover_url", JSONObject.NULL)
                put("local_cover_path", JSONObject.NULL)
                put("local_path", JSONObject.NULL)
                put("cache_status", "none")
                put("bitrate_kbps", JSONObject.NULL)
                put("container", JSONObject.NULL)
                put("codec", JSONObject.NULL)
                put("added_at_ms", updatedAtMs)
                put("source_hints", JSONObject())
                put("cue", JSONObject.NULL)
            }
        state.put("track_id", trackId)
        state.put("track", track)
    }
    state.put("position_ms", positionMs.coerceAtLeast(0L))
    state.put("is_playing", isPlaying)
    state.put("volume", 1.0)
    state.put("queue", JSONArray())
    state.put("updated_at_ms", updatedAtMs)
    state.put("host_name", hostName.trim().ifEmpty { "OmniMusic Android" })
    state.put("jam_mode", jamMode)
    return state.toString()
}

internal data class LanPlaybackSummary(
    val hostName: String,
    val trackTitle: String?,
    val artist: String?,
    val isPlaying: Boolean,
    val positionMs: Long,
    val updatedAtMs: Long,
    val jamMode: Boolean,
    val queueSize: Int,
)

/** Parses a `LanPlaybackState` JSON into a display summary; `null` for non-state payloads. */
internal fun parseLanPlaybackState(json: String): LanPlaybackSummary? {
    val obj =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            return null
        }
    if (!obj.has("is_playing") && !obj.has("updated_at_ms")) return null
    val track = obj.optJSONObject("track")
    val artists = track?.optJSONArray("artists")
    val artistText =
        if (artists != null && artists.length() > 0) {
            (0 until artists.length())
                .mapNotNull { index -> artists.optString(index).trim().takeIf { it.isNotEmpty() } }
                .joinToString(", ")
                .takeIf { it.isNotEmpty() }
        } else {
            null
        }
    return LanPlaybackSummary(
        hostName = obj.optString("host_name").trim(),
        trackTitle = track?.optString("title")?.trim()?.takeIf { it.isNotEmpty() },
        artist = artistText,
        isPlaying = obj.optBoolean("is_playing", false),
        positionMs = obj.optLong("position_ms", 0L).coerceAtLeast(0L),
        updatedAtMs = obj.optLong("updated_at_ms", 0L),
        jamMode = obj.optBoolean("jam_mode", false),
        queueSize = obj.optJSONArray("queue")?.length() ?: 0,
    )
}

internal data class LanPingSummary(
    val rttMs: Long,
    val offsetMs: Long,
    val serverTimeMs: Long,
)

/** Parses `ClockSync` JSON returned by `lanClientPingJson`; `null` for foreign payloads. */
internal fun parseLanPing(json: String): LanPingSummary? {
    val obj =
        try {
            JSONObject(json)
        } catch (_: Exception) {
            return null
        }
    if (!obj.has("rtt_ms") && !obj.has("server_time_ms")) return null
    return LanPingSummary(
        rttMs = obj.optLong("rtt_ms", 0L).coerceAtLeast(0L),
        offsetMs = obj.optLong("offset_ms", 0L),
        serverTimeMs = obj.optLong("server_time_ms", 0L),
    )
}

internal fun formatPlaybackPosition(positionMs: Long): String {
    val totalSeconds = positionMs.coerceAtLeast(0L) / 1000L
    return String.format(Locale.US, "%d:%02d", totalSeconds / 60L, totalSeconds % 60L)
}

/** One-line human summary of a remote LAN playback state. */
internal fun describeLanPlayback(summary: LanPlaybackSummary): String {
    val title = summary.trackTitle ?: "—"
    val artist = summary.artist?.let { " — $it" }.orEmpty()
    val host = summary.hostName.ifBlank { "?" }
    val transport = if (summary.isPlaying) "▶" else "⏸"
    val jam = if (summary.jamMode) " · Jam" else ""
    return "$transport $title$artist · ${formatPlaybackPosition(summary.positionMs)} · $host$jam"
}
