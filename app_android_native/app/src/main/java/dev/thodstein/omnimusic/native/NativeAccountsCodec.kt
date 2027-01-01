package dev.thodstein.omnimusic.native

import dev.thodstein.omnimusic.core.NativeTrack
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.util.Locale

/**
 * Pure Kotlin models and JSON parsers for the 1.0.0 account features: Deezer library/Flow
 * tuners, Spotify and YouTube accounts, external service playlist import, chart selection and
 * microphone recognition.
 *
 * Everything in this file is Android-free so it can be unit tested on the JVM. The JSON shapes
 * mirror the Rust core (`core_api::api`, `deezer_full::library`, `accounts::spotify::models`,
 * `accounts::youtube::YtPlaylistInfo`, `core_models::ServicePlaylistImport`).
 */

/** Secure storage keys for streaming account secrets (never stored in prefs or SQLite). */
internal object AccountSecretKeys {
    const val SPOTIFY_SP_DC = "spotify.sp_dc"
    const val SPOTIFY_SP_KEY = "spotify.sp_key"
    const val YOUTUBE_COOKIE = "youtube.cookie"

    val SPOTIFY_KEYS: List<String> = listOf(SPOTIFY_SP_DC, SPOTIFY_SP_KEY)
    val YOUTUBE_KEYS: List<String> = listOf(YOUTUBE_COOKIE)
    val ALL: List<String> = SPOTIFY_KEYS + YOUTUBE_KEYS
}

internal const val MAX_ACCOUNT_SECRET_LENGTH = 4096

internal data class SpotifyAccountStatus(
    val configured: Boolean = false,
    val displayName: String? = null,
    val userId: String? = null,
    val error: String? = null,
)

internal data class YoutubeAccountStatus(
    val configured: Boolean = false,
    val name: String? = null,
    val photoUrl: String? = null,
    val error: String? = null,
)

internal data class AccountsStatus(
    val spotify: SpotifyAccountStatus = SpotifyAccountStatus(),
    val youtube: YoutubeAccountStatus = YoutubeAccountStatus(),
)

internal data class SpotifyProfileData(
    val id: String,
    val displayName: String? = null,
    val email: String? = null,
    val imageUrl: String? = null,
)

internal data class YtProfileData(
    val name: String,
    val photoUrl: String? = null,
)

/** Unified playlist summary for Deezer (`title`/`public`) and Spotify/YouTube (`name`). */
internal data class RemotePlaylistInfo(
    val id: String,
    val name: String,
    val description: String? = null,
    val trackCount: Int? = null,
    val owner: String? = null,
    val coverUrl: String? = null,
    val publicPlaylist: Boolean? = null,
)

internal data class DeezerFlowTuner(
    val id: String,
    val title: String,
)

internal data class ServicePlaylistImportData(
    val service: String,
    val kind: String,
    val id: String,
    val name: String,
    val owner: String? = null,
    val description: String? = null,
    val coverUrl: String? = null,
    val tracks: List<NativeTrack> = emptyList(),
)

internal data class DetectedServiceLink(
    val service: String,
    val kind: String,
    val id: String,
    val storefront: String? = null,
)

internal data class AcoustidMatch(
    val recordingId: String? = null,
    val title: String,
    val artists: List<String>,
    val release: String? = null,
    val score: Double = 0.0,
) {
    /** Human readable label `Title — Artist, Artist` (falls back to the title). */
    val label: String
        get() =
            listOf(title.trim(), artists.joinToString(", ").trim())
                .filter { it.isNotEmpty() }
                .joinToString(" — ")
                .ifEmpty { title.trim() }

    /** Score as a 0..100 percentage. */
    val scorePercent: Int
        get() = (score.coerceIn(0.0, 1.0) * 100.0).toInt()
}

// ---- Accounts status / profiles -------------------------------------------------------------

/** Parses `accountsStatusJson()`; malformed payloads fall back to an empty status. */
internal fun parseAccountsStatus(json: String?): AccountsStatus {
    val text = json?.trim().orEmpty()
    if (text.isEmpty() || !text.startsWith("{")) return AccountsStatus()
    val obj = runCatching { JSONObject(text) }.getOrNull() ?: return AccountsStatus()
    return runCatching {
        val spotify = obj.optJSONObject("spotify")
        val youtube = obj.optJSONObject("youtube")
        AccountsStatus(
            spotify =
                SpotifyAccountStatus(
                    configured = spotify.optBool("configured"),
                    displayName = spotify.optTextOrNull("display_name"),
                    userId = spotify.optTextOrNull("user_id"),
                    error = spotify.optTextOrNull("error"),
                ),
            youtube =
                YoutubeAccountStatus(
                    configured = youtube.optBool("configured"),
                    name = youtube.optTextOrNull("name"),
                    photoUrl = youtube.optTextOrNull("photo_url"),
                    error = youtube.optTextOrNull("error"),
                ),
        )
    }.getOrElse { AccountsStatus() }
}

/** Parses the Spotify profile JSON (`{id, display_name, email, image_url}`). */
internal fun parseSpotifyProfile(json: String?): SpotifyProfileData? {
    val obj = json?.trim().orEmpty().let { runCatching { JSONObject(it) }.getOrNull() } ?: return null
    val id = obj.optTextOrNull("id") ?: return null
    return SpotifyProfileData(
        id = id,
        displayName = obj.optTextOrNull("display_name"),
        email = obj.optTextOrNull("email"),
        imageUrl = obj.optTextOrNull("image_url"),
    )
}

/** Parses the YouTube profile JSON (`{name, photo_url}`). */
internal fun parseYoutubeProfile(json: String?): YtProfileData? {
    val obj = json?.trim().orEmpty().let { runCatching { JSONObject(it) }.getOrNull() } ?: return null
    val name = obj.optTextOrNull("name") ?: return null
    return YtProfileData(name = name, photoUrl = obj.optTextOrNull("photo_url"))
}

// ---- Playlists / Flow tuners ----------------------------------------------------------------

/**
 * Parses a playlist array from Deezer (`{id, title, description, track_count, owner, public}`),
 * Spotify (`{id, name, description, track_count, owner, cover_url}`) or YouTube
 * (`{id, name, description, track_count, owner, cover_url}`). Entries without an id are skipped.
 */
internal fun parseRemotePlaylists(json: String?): List<RemotePlaylistInfo> {
    val text = json?.trim().orEmpty()
    if (!text.startsWith("[")) return emptyList()
    val array = runCatching { JSONArray(text) }.getOrNull() ?: return emptyList()
    val out = ArrayList<RemotePlaylistInfo>(array.length())
    for (index in 0 until array.length()) {
        val obj = array.optJSONObject(index) ?: continue
        val id = obj.optTextOrNull("id") ?: continue
        val name = obj.optTextOrNull("name") ?: obj.optTextOrNull("title") ?: continue
        val trackCount =
            obj
                .optIntOrNull("track_count")
                ?.coerceAtLeast(0)
        val publicValue =
            if (obj.has("public") && !obj.isNull("public")) obj.optBool("public") else null
        out.add(
            RemotePlaylistInfo(
                id = id,
                name = name,
                description = obj.optTextOrNull("description"),
                trackCount = trackCount,
                owner = obj.optTextOrNull("owner"),
                coverUrl = obj.optTextOrNull("cover_url"),
                publicPlaylist = publicValue,
            ),
        )
    }
    return out
}

/** Parses Deezer Flow tuners (`[{"id","title"}]`); malformed entries are skipped. */
internal fun parseDeezerFlowTuners(json: String?): List<DeezerFlowTuner> {
    val text = json?.trim().orEmpty()
    if (!text.startsWith("[")) return emptyList()
    val array = runCatching { JSONArray(text) }.getOrNull() ?: return emptyList()
    val out = ArrayList<DeezerFlowTuner>(array.length())
    for (index in 0 until array.length()) {
        val obj = array.optJSONObject(index) ?: continue
        val id = obj.optTextOrNull("id") ?: continue
        val title = obj.optTextOrNull("title") ?: continue
        out.add(DeezerFlowTuner(id = id, title = title))
    }
    return out
}

// ---- Service playlist import ----------------------------------------------------------------

/** Parses `importServicePlaylistJson` (`ServicePlaylistImport`); invalid JSON yields `null`. */
internal fun parseServicePlaylistImport(json: String?): ServicePlaylistImportData? {
    val text = json?.trim().orEmpty()
    if (text.isEmpty() || !text.startsWith("{")) return null
    val obj = runCatching { JSONObject(text) }.getOrNull() ?: return null
    val service = obj.optTextOrNull("service") ?: return null
    val name = obj.optTextOrNull("name") ?: return null
    val tracksJson = obj.optJSONArray("tracks")?.toString()
    val tracks = if (tracksJson != null) parseNativeTracksJson(tracksJson) else emptyList()
    return ServicePlaylistImportData(
        service = service,
        kind = obj.optTextOrNull("kind").orEmpty(),
        id = obj.optTextOrNull("id").orEmpty(),
        name = name,
        owner = obj.optTextOrNull("owner"),
        description = obj.optTextOrNull("description"),
        coverUrl = obj.optTextOrNull("cover_url"),
        tracks = tracks,
    )
}

/** Parses `detectServiceLinkJson` (`{service,kind,id,storefront}`); `null` for unsupported input. */
internal fun parseDetectedServiceLink(json: String?): DetectedServiceLink? {
    val text = json?.trim().orEmpty()
    if (text.isEmpty() || !text.startsWith("{")) return null
    val obj = runCatching { JSONObject(text) }.getOrNull() ?: return null
    val service = obj.optTextOrNull("service") ?: return null
    return DetectedServiceLink(
        service = service,
        kind = obj.optTextOrNull("kind").orEmpty(),
        id = obj.optTextOrNull("id").orEmpty(),
        storefront = obj.optTextOrNull("storefront"),
    )
}

/** Maps a service id from the Rust importer to a human readable (English) display name. */
internal fun serviceDisplayName(service: String): String =
    when (service.trim().lowercase(Locale.US)) {
        "spotify" -> "Spotify"
        "apple_music" -> "Apple Music"
        "deezer" -> "Deezer"
        "tidal" -> "Tidal"
        "amazon_music" -> "Amazon Music"
        else -> service.trim()
    }

// ---- Secrets / URL validation ---------------------------------------------------------------

internal enum class SecretInvalidReason { TOO_LONG, WHITESPACE_OR_CONTROL }

internal sealed class SecretValidation {
    data object Empty : SecretValidation()

    data class Valid(
        val value: String,
    ) : SecretValidation()

    data class Invalid(
        val reason: SecretInvalidReason,
    ) : SecretValidation()
}

/**
 * Validates an opaque account secret exactly like the Rust core: trimmed, no whitespace or
 * control characters, at most [MAX_ACCOUNT_SECRET_LENGTH] characters.
 */
internal fun validateAccountSecret(raw: String?): SecretValidation {
    val trimmed = raw?.trim().orEmpty()
    if (trimmed.isEmpty()) return SecretValidation.Empty
    if (trimmed.length > MAX_ACCOUNT_SECRET_LENGTH) {
        return SecretValidation.Invalid(SecretInvalidReason.TOO_LONG)
    }
    if (trimmed.any { it.isWhitespace() || it.isISOControl() }) {
        return SecretValidation.Invalid(SecretInvalidReason.WHITESPACE_OR_CONTROL)
    }
    return SecretValidation.Valid(trimmed)
}

/** Returns the sanitized secret or an empty string when the value is empty or invalid. */
internal fun sanitizeAccountSecret(raw: String?): String =
    (validateAccountSecret(raw) as? SecretValidation.Valid)?.value.orEmpty()

/**
 * Normalizes a cookie header for `youtubeLogin`/`accountsConfigure`: trimmed, single line, no
 * control characters. Cookie pairs are separated by `; ` so spaces inside the header are valid.
 * Returns `null` when the input is empty or spans multiple lines.
 */
internal fun normalizeCookieHeader(raw: String?): String? {
    val trimmed = raw?.trim().orEmpty()
    if (trimmed.isEmpty()) return null
    if (trimmed.any { it.isISOControl() }) return null
    return trimmed
}

/**
 * Returns the stable remote id stored in `sourceHints[key]` (e.g. `deezer`, `spotify`) for
 * playlist/favorite writes. URLs, whitespace and overlong values are rejected.
 */
internal fun remoteHintId(
    track: NativeTrack,
    key: String,
): String? {
    val value = track.sourceHints[key]?.trim().orEmpty()
    if (value.isEmpty() || value.contains("://")) return null
    if (value.any { it.isWhitespace() || it.isISOControl() }) return null
    if (value.length > 128) return null
    return value
}

/** Returns the YouTube video id of [track] (`youtubeId` field or the `youtube` source hint). */
internal fun youtubeVideoId(track: NativeTrack): String? {
    val direct = track.youtubeId?.trim().orEmpty()
    if (direct.isNotEmpty() && !direct.contains("://") && !direct.contains(" ")) return direct
    return remoteHintId(track, "youtube")
}

/** Keeps only trimmed, unique, non-blank track/artist ids (used for playlist writes). */
internal fun sanitizeRemoteIds(ids: List<String>): List<String> {
    val out = LinkedHashSet<String>()
    for (raw in ids) {
        val value = raw.trim()
        if (value.isEmpty()) continue
        if (value.any { it.isWhitespace() || it.isISOControl() }) continue
        if (value.length > 128) continue
        out.add(value)
    }
    return out.toList()
}

/**
 * Returns the value when [raw] is an `http(s)://` URL without whitespace or control characters;
 * otherwise `null`. Used to validate Canvas video URLs before handing them to ExoPlayer.
 */
internal fun validateHttpUrl(raw: String?): String? {
    val value = raw?.trim().orEmpty()
    if (value.isEmpty()) return null
    val lower = value.lowercase(Locale.US)
    if (!lower.startsWith("http://") && !lower.startsWith("https://")) return null
    if (value.any { it.isWhitespace() || it.isISOControl() }) return null
    return value
}

// ---- Web login policy / rejected candidate guard --------------------------------------------

/**
 * Returns `true` when the login WebView may load [rawUrl]: only absolute `https://` URLs whose
 * host is in [target]'s allowlist, without embedded userinfo or a non-default port. Every other
 * scheme (`http`, `file`, `javascript`, `content`, `intent`, ...) is rejected.
 */
internal fun isAllowedWebLoginUrl(
    rawUrl: String?,
    target: WebLoginTarget,
): Boolean {
    val text = rawUrl?.trim().orEmpty()
    if (text.isEmpty()) return false
    if (text.any { it.isWhitespace() || it.isISOControl() }) return false
    if (!text.startsWith("https://", ignoreCase = true)) return false
    val afterScheme = text.substring("https://".length)
    if (afterScheme.any { it == '\\' }) return false
    val authority = afterScheme.substringBefore('/').substringBefore('?').substringBefore('#')
    if (authority.isEmpty()) return false
    if (authority.contains('@')) return false
    // IPv6 literals and arbitrary hosts are never part of an allowlisted domain.
    if (authority.startsWith("[")) return false
    val colon = authority.lastIndexOf(':')
    val host =
        if (colon >= 0) {
            val port = authority.substring(colon + 1)
            if (port != "443") return false
            authority.substring(0, colon)
        } else {
            authority
        }
    return webLoginAllowedHost(target, host)
}

private const val HEX_DIGITS = "0123456789abcdef"

/**
 * SHA-256 fingerprint (hex) of a login candidate. Only the fingerprint is kept in memory to
 * remember rejected WebView candidates; the secret itself is never logged or stored.
 */
internal fun loginCandidateSignature(vararg parts: String): String {
    val digest = MessageDigest.getInstance("SHA-256")
    for (part in parts) {
        digest.update(part.toByteArray(Charsets.UTF_8))
        digest.update(0.toByte())
    }
    val bytes = digest.digest()
    val hex = StringBuilder(bytes.size * 2)
    for (byte in bytes) {
        val value = byte.toInt() and 0xFF
        hex.append(HEX_DIGITS[value ushr 4])
        hex.append(HEX_DIGITS[value and 0x0F])
    }
    return hex.toString()
}

/**
 * Remembers the fingerprint of the last rejected WebView login candidate so the polling loop
 * stops re-submitting the same rejected cookie/token until the captured value changes.
 */
internal class RejectedSecretGuard {
    private var rejectedSignature: String? = null

    /** Returns `true` when [candidateSignature] differs from the last rejected candidate. */
    fun shouldAttempt(candidateSignature: String): Boolean = candidateSignature != rejectedSignature

    /** Marks [candidateSignature] as rejected by the core; polling keeps waiting for a new value. */
    fun markRejected(candidateSignature: String) {
        rejectedSignature = candidateSignature
    }

    /** Forgets the rejected candidate (e.g. when the login target changes). */
    fun reset() {
        rejectedSignature = null
    }
}

// ---- Local import deduplication -------------------------------------------------------------

/** Normalized provider source key stored in `track_sources.source_id`. */
internal fun normalizeSourceHintKey(raw: String?): String = raw?.trim()?.lowercase(Locale.US).orEmpty()

/**
 * Sanitizes a provider remote id for `track_sources.remote_id`: trimmed, no URL schemes, no
 * whitespace or control characters. Returns an empty string when the value is unusable.
 */
internal fun normalizeSourceRemoteId(raw: String?): String {
    val value = raw?.trim().orEmpty()
    if (value.isEmpty()) return ""
    if (value.contains("://")) return ""
    if (value.any { it.isWhitespace() || it.isISOControl() }) return ""
    return value
}

/** A normalized `(source_id, remote_id)` pair used to match an imported track locally. */
internal data class TrackSourceKey(
    val sourceId: String,
    val remoteId: String,
)

/**
 * Extracts sanitized, de-duplicated provider keys from [sourceHints] (plus the dedicated
 * [youtubeId]), preserving declaration order. Keys are trimmed and lowercased.
 */
internal fun trackSourceKeys(
    sourceHints: Map<String, String>,
    youtubeId: String? = null,
): List<TrackSourceKey> {
    val out = LinkedHashSet<TrackSourceKey>()
    for ((rawKey, rawValue) in sourceHints) {
        val key = normalizeSourceHintKey(rawKey)
        val value = normalizeSourceRemoteId(rawValue)
        if (key.isEmpty() || value.isEmpty()) continue
        if (key.any { it.isWhitespace() || it.isISOControl() }) continue
        out.add(TrackSourceKey(sourceId = key, remoteId = value))
    }
    val yt = normalizeSourceRemoteId(youtubeId)
    if (yt.isNotEmpty()) out.add(TrackSourceKey(sourceId = "youtube", remoteId = yt))
    return out.toList()
}

/** Builds the sanitized hint map persisted with a [TrackRecord]. */
internal fun trackSourceHints(
    sourceHints: Map<String, String>,
    youtubeId: String? = null,
): Map<String, String> {
    val out = LinkedHashMap<String, String>()
    for (key in trackSourceKeys(sourceHints, youtubeId)) {
        out[key.sourceId] = key.remoteId
    }
    return out
}

/**
 * Returns the first existing local track id reported by [lookup] for any of [sourceKeys], or
 * `null` when no provider key matches an already stored track.
 */
internal fun matchExistingTrackId(
    sourceKeys: List<TrackSourceKey>,
    lookup: (String, String) -> String?,
): String? {
    for (key in sourceKeys) {
        val existing = runCatching { lookup(key.sourceId, key.remoteId) }.getOrNull()?.trim().orEmpty()
        if (existing.isNotEmpty()) return existing
    }
    return null
}

/** Normalizes a local playlist name for reuse: trimmed and capped at the 300-char column limit. */
internal fun normalizePlaylistName(raw: String?): String = raw?.trim().orEmpty().take(300)

// ---- Cookie helpers (WebView login) ---------------------------------------------------------

/**
 * Extracts one cookie value from a `CookieManager.getCookie()` header (`name=value; name2=value2`).
 * Returns `null` when the cookie is absent or its value is empty.
 */
internal fun extractCookieValue(
    header: String?,
    name: String,
): String? {
    val text = header.orEmpty()
    if (text.isBlank()) return null
    for (part in text.split(';')) {
        val pair = part.trim()
        val separator = pair.indexOf('=')
        if (separator <= 0) continue
        if (!pair.substring(0, separator).trim().equals(name, ignoreCase = true)) continue
        val value = pair.substring(separator + 1).trim().trim('"')
        if (value.isNotEmpty()) return value
    }
    return null
}

/**
 * Merges cookie headers from multiple hosts (`music.youtube.com`, `accounts.google.com`) into
 * one `name=value; name=value` header. Later sources override earlier ones with the same name.
 */
internal fun mergeCookieHeaders(vararg headers: String?): String {
    val merged = LinkedHashMap<String, String>()
    for (header in headers) {
        for (part in header.orEmpty().split(';')) {
            val pair = part.trim()
            val separator = pair.indexOf('=')
            if (separator <= 0) continue
            val name = pair.substring(0, separator).trim()
            val value = pair.substring(separator + 1).trim()
            if (name.isEmpty() || value.isEmpty()) continue
            if (name.any { it.isWhitespace() || it.isISOControl() }) continue
            if (value.any { it.isISOControl() }) continue
            merged[name] = value
        }
    }
    return merged.entries.joinToString("; ") { "${it.key}=${it.value}" }
}

/**
 * Builds the cookie header expected by `youtubeLogin`: cookies for YouTube Music (and Google)
 * hosts must contain `SAPISID` or `__Secure-3PAPISID`. Returns `null` when neither is present.
 */
internal fun buildYoutubeCookieHeader(
    youtubeCookie: String?,
    googleCookie: String?,
): String? {
    val merged = mergeCookieHeaders(youtubeCookie, googleCookie)
    if (merged.isEmpty()) return null
    val hasSapisid =
        extractCookieValue(merged, "SAPISID") != null ||
            extractCookieValue(merged, "__Secure-3PAPISID") != null
    if (!hasSapisid) return null
    return merged
}

/**
 * Decodes the raw result delivered to `WebView.evaluateJavascript` (a JSON literal: quoted
 * string, number, `null`, ...). Returns `null` for empty/`null` results.
 */
internal fun decodeJavascriptResult(raw: String?): String? {
    val text = raw?.trim().orEmpty()
    if (text.isEmpty() || text == "null") return null
    if (text.startsWith("\"")) {
        val unquoted = runCatching { org.json.JSONTokener(text).nextValue() as? String }.getOrNull()
        if (unquoted != null) return unquoted
    }
    return text
}

/**
 * Parses the Qobuz web-player token probe result: raw token string, JSON string or JSON object
 * (`{"token":"..."}` / `{"user_auth_token":"..."}`). Returns `null` when no valid token is found.
 */
internal fun extractQobuzToken(raw: String?): String? {
    val text = raw?.trim().orEmpty()
    if (text.isEmpty()) return null
    val candidate =
        if (text.startsWith("{")) {
            val obj = runCatching { JSONObject(text) }.getOrNull() ?: return null
            obj.optTextOrNull("token")
                ?: obj.optTextOrNull("user_auth_token")
                ?: obj.optTextOrNull("auth_token")
        } else {
            text.trim('"').trim()
        }
    val token = candidate?.trim().orEmpty()
    if (token.isEmpty() || token.length > 512) return null
    if (token.any { it.isWhitespace() || it.isISOControl() }) return null
    return token
}

// ---- Spotify recommendation seeds -----------------------------------------------------------

/**
 * Collects distinct Spotify track ids from `sourceHints` maps (local favorites) as recommendation
 * seeds, keeping the original order and capping the result at [maxSeeds].
 */
internal fun selectSpotifySeeds(
    sourceHints: List<Map<String, String>>,
    maxSeeds: Int = 5,
    hintKey: String = "spotify",
): List<String> {
    if (maxSeeds <= 0) return emptyList()
    val out = LinkedHashSet<String>()
    for (hints in sourceHints) {
        val value = hints[hintKey]?.trim().orEmpty()
        if (value.isEmpty()) continue
        if (value.any { it.isWhitespace() || it.isISOControl() }) continue
        if (value.length > 128) continue
        out.add(value)
        if (out.size >= maxSeeds) break
    }
    return out.toList()
}

// ---- Charts preferences ---------------------------------------------------------------------

internal const val CHARTS_PROVIDER_DEEZER = "deezer"
internal const val CHARTS_PROVIDER_APPLE = "apple"

/** Normalizes the persisted charts provider; unknown values fall back to `deezer`. */
internal fun normalizeChartsProvider(raw: String?): String =
    when (raw?.trim()?.lowercase(Locale.US)) {
        "apple", "apple_music", "applemusic" -> CHARTS_PROVIDER_APPLE
        else -> CHARTS_PROVIDER_DEEZER
    }

/** Normalizes a two-letter storefront code (`de` -> `DE`); blank/invalid input yields `null`. */
internal fun normalizeChartsCountry(raw: String?): String? {
    val code = raw?.trim()?.uppercase(Locale.US).orEmpty()
    if (code.length != 2) return null
    if (!code.all { it in 'A'..'Z' }) return null
    return code
}

// ---- Microphone recognition -----------------------------------------------------------------

internal data class MicFingerprintResult(
    val fingerprint: String,
    val durationS: Int,
)

/** Parses `mic_fingerprint_pcm_json` (`{fingerprint, duration_s}`). */
internal fun parseMicFingerprint(json: String?): MicFingerprintResult? {
    val obj = json?.trim().orEmpty().let { runCatching { JSONObject(it) }.getOrNull() } ?: return null
    val fingerprint = obj.optTextOrNull("fingerprint") ?: return null
    val duration = obj.optIntOrNull("duration_s")?.takeIf { it > 0 } ?: return null
    return MicFingerprintResult(fingerprint = fingerprint, durationS = duration)
}

/** Parses the AcoustID lookup response (`[{recording_id,title,artists,score,release}]`). */
internal fun parseAcoustidMatches(json: String?): List<AcoustidMatch> {
    val text = json?.trim().orEmpty()
    if (!text.startsWith("[")) return emptyList()
    val array = runCatching { JSONArray(text) }.getOrNull() ?: return emptyList()
    val out = ArrayList<AcoustidMatch>(array.length())
    for (index in 0 until array.length()) {
        val obj = array.optJSONObject(index) ?: continue
        val title = obj.optTextOrNull("title") ?: continue
        val artists =
            obj
                .optJSONArray("artists")
                ?.let { entries ->
                    (0 until entries.length())
                        .mapNotNull { i -> entries.optString(i, "").trim().takeIf { it.isNotEmpty() } }
                }.orEmpty()
        val rawScore = obj.opt("score")
        val score =
            when (rawScore) {
                is Number -> rawScore.toDouble()
                is String -> rawScore.trim().toDoubleOrNull() ?: 0.0
                null -> 0.0
                else -> 0.0
            }
        out.add(
            AcoustidMatch(
                recordingId = obj.optTextOrNull("recording_id"),
                title = title,
                artists = artists,
                release = obj.optTextOrNull("release"),
                score = score,
            ),
        )
    }
    return out.sortedByDescending { it.score }
}

/** Best (highest scoring) AcoustID match, or `null` when nothing matched. */
internal fun bestAcoustidMatch(matches: List<AcoustidMatch>): AcoustidMatch? = matches.maxByOrNull { it.score }

internal enum class MicRecognizePhase { IDLE, RECORDING, PROCESSING, RESULT, ERROR }

/** Immutable microphone recognition state (used by the Compose screen and unit tests). */
internal data class MicRecognizeState(
    val phase: MicRecognizePhase = MicRecognizePhase.IDLE,
    val remainingSeconds: Int = OmniCore.MIC_MAX_SECONDS,
    val progress: Float = 0f,
    val match: AcoustidMatch? = null,
    val message: String? = null,
) {
    val isRecording: Boolean get() = phase == MicRecognizePhase.RECORDING

    val isBusy: Boolean get() = phase == MicRecognizePhase.RECORDING || phase == MicRecognizePhase.PROCESSING
}

/** Bytes captured for [recordedBytes] of mono 16-bit PCM at [sampleRate] Hz. */
internal fun micRecordedSeconds(
    recordedBytes: Int,
    sampleRate: Int,
): Double {
    if (sampleRate <= 0 || recordedBytes <= 0) return 0.0
    return recordedBytes.toDouble() / 2.0 / sampleRate.toDouble()
}

/** Total byte budget for [maxSeconds] of mono 16-bit PCM at [sampleRate] Hz. */
internal fun micMaxBytes(
    sampleRate: Int,
    maxSeconds: Int,
): Int = sampleRate.coerceAtLeast(0) * 2 * maxSeconds.coerceAtLeast(0)

/**
 * Advances the recognition state while recording: updates progress (0..1) and the remaining
 * whole seconds; recording stops (phase `PROCESSING`) once the byte budget is reached.
 */
internal fun micRecordingState(
    recordedBytes: Int,
    sampleRate: Int,
    maxSeconds: Int = OmniCore.MIC_MAX_SECONDS,
): MicRecognizeState {
    val total = micMaxBytes(sampleRate, maxSeconds).coerceAtLeast(1)
    val recorded = recordedBytes.coerceAtLeast(0)
    val progress = (recorded.toFloat() / total.toFloat()).coerceIn(0f, 1f)
    val elapsed = micRecordedSeconds(recorded, sampleRate)
    val remaining = (maxSeconds - elapsed.toInt()).coerceAtLeast(0)
    val finished = recorded >= total
    return MicRecognizeState(
        phase = if (finished) MicRecognizePhase.PROCESSING else MicRecognizePhase.RECORDING,
        remainingSeconds = remaining,
        progress = progress,
    )
}

// ---- Tolerant JSON helpers ------------------------------------------------------------------

private fun JSONObject?.optBool(key: String): Boolean {
    val source = this ?: return false
    if (!source.has(key) || source.isNull(key)) return false
    val raw = source.opt(key)
    return when (raw) {
        is Boolean -> raw
        is Number -> raw.toInt() != 0
        is String -> raw.trim().equals("true", ignoreCase = true) || raw.trim() == "1"
        null -> false
        else -> false
    }
}

private fun JSONObject.optIntOrNull(key: String): Int? {
    if (!has(key) || isNull(key)) return null
    val raw = opt(key)
    return when (raw) {
        is Number -> raw.toInt()
        is String -> raw.trim().toIntOrNull()
        null -> null
        else -> null
    }
}

private fun JSONObject?.optTextOrNull(key: String): String? {
    val source = this ?: return null
    if (!source.has(key) || source.isNull(key)) return null
    val text = source.optString(key, "").trim()
    return text.takeIf { it.isNotEmpty() && it != "null" }
}
