package dev.thodstein.omnimusic.native

import android.content.Context
import dev.thodstein.omnimusic.core.NativeTrack
import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale

/**
 * Pure JSON/text helpers for the native built-in sources settings (Deezer ARL, Qobuz,
 * Monochrome, keyless sources).
 *
 * The status JSON shape mirrors `CoreBridge.sourcesStatusJson()` in the Flutter client:
 * `{cascade_order, deezer:{logged_in,name,offer,premium,error}, qobuz:{configured,email},
 * monochrome:{configured,session_configured,servers,base_url}, jiosaavn:{enabled,base_url},
 * muzofond:{enabled,base_url}, soundcloud:{enabled}, bandcamp:{enabled}, relays:{count},
 * preview:{enabled}}`.
 */
internal object SourceSecrets {
    const val DEEZER_ARL = "deezer.arl"
    const val QOBUZ_TOKEN = "qobuz.token"
    const val QOBUZ_EMAIL = "qobuz.email"
    const val QOBUZ_APP_ID = "qobuz.app_id"
    const val QOBUZ_APP_SECRET = "qobuz.app_secret"
    const val MONOCHROME_SESSION = "monochrome.session"
    const val MONOCHROME_SERVERS = "monochrome.servers"

    /** Keys cleared on Qobuz logout. */
    val QOBUZ_KEYS: List<String> =
        listOf(QOBUZ_TOKEN, QOBUZ_EMAIL, QOBUZ_APP_ID, QOBUZ_APP_SECRET)

    val ALL: List<String> =
        listOf(
            DEEZER_ARL,
            QOBUZ_TOKEN,
            QOBUZ_EMAIL,
            QOBUZ_APP_ID,
            QOBUZ_APP_SECRET,
            MONOCHROME_SESSION,
            MONOCHROME_SERVERS,
        )
}

/** Default resolver cascade order reported by the Rust core (preview is always last). */
internal val DEFAULT_CASCADE_ORDER: List<String> =
    listOf(
        "relays",
        "deezer",
        "qobuz",
        "monochrome",
        "ytm",
        "yt_video",
        "soundcloud",
        "bandcamp",
        "jiosaavn",
        "muzofond",
        "audius",
        "preview",
    )

internal data class SourcesStatus(
    val cascadeOrder: List<String> = DEFAULT_CASCADE_ORDER,
    val deezerLoggedIn: Boolean = false,
    val deezerName: String? = null,
    val deezerOffer: String? = null,
    val deezerPremium: Boolean = false,
    val deezerError: String? = null,
    val qobuzConfigured: Boolean = false,
    val qobuzEmail: String? = null,
    val monochromeConfigured: Boolean = false,
    val monochromeSessionConfigured: Boolean = false,
    val monochromeServers: List<String> = emptyList(),
    val monochromeBaseUrl: String = "",
    val jiosaavnEnabled: Boolean = false,
    val jiosaavnBaseUrl: String = "",
    val muzofondEnabled: Boolean = false,
    val muzofondBaseUrl: String = "",
    val audiusEnabled: Boolean = false,
    val audiusBaseUrl: String = "",
    val soundcloudEnabled: Boolean = false,
    val bandcampEnabled: Boolean = false,
    val relaysCount: Int = 0,
    val previewEnabled: Boolean = false,
)

internal data class QobuzCredentials(
    val token: String,
    val email: String,
    val appId: String,
    val appSecret: String,
)

/** Raw secrets as read from secure storage before per-source sanitization. */
internal data class StoredSourceSecrets(
    val qobuzToken: String = "",
    val qobuzEmail: String = "",
    val qobuzAppId: String = "",
    val qobuzAppSecret: String = "",
    val monochromeSession: String = "",
    val monochromeServers: String = "",
    val deezerArl: String = "",
)

/** Sanitized values ready for `sources_configure` (poisoned sections are dropped). */
internal data class SanitizedSourceSecrets(
    val qobuzToken: String = "",
    val qobuzEmail: String = "",
    val qobuzAppId: String = "",
    val qobuzAppSecret: String = "",
    val monochromeSession: String = "",
    val monochromeServersJson: String = "[]",
    val deezerArl: String = "",
    val warnings: List<String> = emptyList(),
)

/** Parses `sourcesStatusJson()` tolerantly; malformed or partial payloads fall back to defaults. */
internal fun parseStatus(json: String): SourcesStatus {
    if (json.isBlank()) return SourcesStatus()
    val obj =
        runCatching { JSONObject(json.trim()) }.getOrNull()
            ?: return SourcesStatus()
    return runCatching {
        val deezer = obj.objectOrNull("deezer")
        val qobuz = obj.objectOrNull("qobuz")
        val monochrome = obj.objectOrNull("monochrome")
        val jiosaavn = obj.objectOrNull("jiosaavn")
        val muzofond = obj.objectOrNull("muzofond")
        val audius = obj.objectOrNull("audius")
        val soundcloud = obj.objectOrNull("soundcloud")
        val bandcamp = obj.objectOrNull("bandcamp")
        val relays = obj.objectOrNull("relays")
        val preview = obj.objectOrNull("preview")
        SourcesStatus(
            cascadeOrder = parseCascadeOrder(obj),
            deezerLoggedIn = deezer.optBool("logged_in"),
            deezerName = deezer.optTextOrNull("name"),
            deezerOffer = deezer.optTextOrNull("offer"),
            deezerPremium = deezer.optBool("premium"),
            deezerError = deezer.optTextOrNull("error"),
            qobuzConfigured = qobuz.optBool("configured"),
            qobuzEmail = qobuz.optTextOrNull("email"),
            monochromeConfigured = monochrome.optBool("configured"),
            monochromeSessionConfigured = monochrome.optBool("session_configured"),
            monochromeServers = parseStringList(monochrome?.optJSONArray("servers")),
            monochromeBaseUrl = monochrome.optTextOrNull("base_url") ?: "",
            jiosaavnEnabled = jiosaavn.optBool("enabled"),
            jiosaavnBaseUrl = jiosaavn.optTextOrNull("base_url") ?: "",
            muzofondEnabled = muzofond.optBool("enabled"),
            muzofondBaseUrl = muzofond.optTextOrNull("base_url") ?: "",
            audiusEnabled = audius.optBool("enabled"),
            audiusBaseUrl = audius.optTextOrNull("base_url") ?: "",
            soundcloudEnabled = soundcloud.optBool("enabled"),
            bandcampEnabled = bandcamp.optBool("enabled"),
            relaysCount = relays.optIntValue("count").coerceAtLeast(0),
            previewEnabled = preview.optBool("enabled"),
        )
    }.getOrElse { SourcesStatus() }
}

/**
 * Parses `Vec<NativeTrack>` JSON produced by `map_track` + serde_json (`snake_case` fields,
 * including `source_hints`). Malformed entries are skipped instead of throwing.
 */
internal fun parseNativeTracksJson(raw: String): List<NativeTrack> {
    val text = raw.trim()
    if (!text.startsWith("[")) return emptyList()
    val array = runCatching { JSONArray(text) }.getOrNull() ?: return emptyList()
    val out = ArrayList<NativeTrack>(array.length())
    for (index in 0 until array.length()) {
        val obj = array.optJSONObject(index) ?: continue
        val title = obj.optTextOrNull("title") ?: continue
        val id = obj.optTextOrNull("id") ?: title
        val hintsObject = obj.objectOrNull("source_hints") ?: obj.objectOrNull("sourceHints")
        val hints = LinkedHashMap<String, String>()
        hintsObject?.let { hints.putAll(parseSourceHints(it.toString())) }
        val youtubeId =
            obj.optTextOrNull("youtube_id")
                ?: obj.optTextOrNull("youtubeId")
                ?: hints["youtube"]
        if (!youtubeId.isNullOrBlank() && !youtubeId.contains("://")) {
            hints["youtube"] = youtubeId
        }
        out.add(
            NativeTrack(
                id = id,
                title = title,
                artists = parseStringList(obj.optJSONArray("artists")),
                album = obj.optTextOrNull("album"),
                durationMs = optLongAny(obj, "duration_ms", "durationMs").coerceAtLeast(0L).toULong(),
                isrc = obj.optTextOrNull("isrc"),
                isExplicit = obj.optBoolAny("is_explicit", "isExplicit"),
                coverUrl = obj.optTextOrNull("cover_url") ?: obj.optTextOrNull("coverUrl"),
                localPath = obj.optTextOrNull("local_path") ?: obj.optTextOrNull("localPath"),
                youtubeId = youtubeId,
                cueStartMs = optULongOrNull(obj, "cue_start_ms", "cueStartMs"),
                cueEndMs = optULongOrNull(obj, "cue_end_ms", "cueEndMs"),
                sourceHints = hints,
            ),
        )
    }
    return out
}

/** Parses `{token, email, app_id, app_secret}` returned by Qobuz login calls. */
internal fun parseQobuzCredentials(json: String): QobuzCredentials? {
    val obj =
        runCatching { JSONObject(json.trim()) }.getOrNull()
            ?: return null
    val token = obj.optTextOrNull("token") ?: return null
    return QobuzCredentials(
        token = token,
        email = obj.optTextOrNull("email").orEmpty(),
        appId = obj.optTextOrNull("app_id").orEmpty(),
        appSecret = obj.optTextOrNull("app_secret").orEmpty(),
    )
}

private val SERVER_SEPARATOR = Regex("[\\r\\n,]+")
private const val MAX_RELAY_SERVERS = 10
private val MONOCHROME_SESSION_REGEX =
    Regex("^[0-9]{10}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}$")

/** Splits the relay server textarea into trimmed, non-empty, unique server URLs. */
internal fun parseServersText(text: String): List<String> {
    val seen = LinkedHashSet<String>()
    for (part in text.split(SERVER_SEPARATOR)) {
        val value = part.trim()
        if (value.isNotEmpty()) seen.add(value)
    }
    return seen.toList()
}

/** Serializes a relay server list into the JSON array string expected by the Rust core. */
internal fun toServersJson(servers: List<String>): String {
    val array = JSONArray()
    val seen = LinkedHashSet<String>()
    for (server in servers) {
        val value = server.trim()
        if (value.isNotEmpty() && seen.add(value)) array.put(value)
    }
    return array.toString()
}

/**
 * Keeps only trimmed, unique `http(s)://` relay origins (max 10) in the given order.
 * Whitespace and control characters reject a candidate so malformed URLs never reach Rust.
 */
internal fun sanitizeRelayServerList(servers: List<String>): List<String> {
    val out = LinkedHashSet<String>()
    for (raw in servers) {
        val value = raw.trim()
        if (value.isEmpty()) continue
        val lower = value.lowercase(Locale.US)
        if (!lower.startsWith("http://") && !lower.startsWith("https://")) continue
        if (value.any { it.isWhitespace() || it.isISOControl() }) continue
        out.add(value)
        if (out.size >= MAX_RELAY_SERVERS) break
    }
    return out.toList()
}

/** Parses a JSON array of relay servers; malformed JSON returns an empty list. */
internal fun sanitizeRelayServersJson(rawJson: String?): List<String> {
    val text = rawJson?.trim().orEmpty()
    if (text.isEmpty()) return emptyList()
    val array = runCatching { JSONArray(text) }.getOrNull() ?: return emptyList()
    val items = ArrayList<String>(array.length())
    for (index in 0 until array.length()) {
        val value = array.optString(index, "").trim()
        if (value.isNotEmpty() && value != "null") items.add(value)
    }
    return sanitizeRelayServerList(items)
}

/** Reads stored `monochrome.servers` (JSON array from us, or legacy plain text). */
internal fun parseStoredServers(raw: String?): List<String> {
    val text = raw?.trim().orEmpty()
    if (text.isEmpty()) return emptyList()
    if (text.startsWith("[")) {
        val array = runCatching { JSONArray(text) }.getOrNull()
        if (array != null) {
            val items = ArrayList<String>(array.length())
            for (index in 0 until array.length()) {
                val value = array.optString(index, "").trim()
                if (value.isNotEmpty() && value != "null") items.add(value)
            }
            return sanitizeRelayServerList(items)
        }
    }
    return sanitizeRelayServerList(parseServersText(text))
}

/** Validates a saved Qobuz credential set; any partial/invalid pair drops the whole section. */
internal fun sanitizeQobuzCredentials(
    token: String?,
    email: String?,
    appId: String?,
    appSecret: String?,
): QobuzCredentials? {
    val cleanToken = token?.trim().orEmpty()
    val cleanEmail = email?.trim().orEmpty()
    val cleanAppId = appId?.trim().orEmpty()
    val cleanSecret = appSecret?.trim().orEmpty()
    if (cleanToken.isEmpty() && cleanEmail.isEmpty() && cleanAppId.isEmpty() && cleanSecret.isEmpty()) {
        return null
    }
    if (cleanToken.isEmpty() || cleanToken.length > 512) return null
    if (cleanToken.any { it.isWhitespace() || it.isISOControl() }) return null
    if (cleanAppId.length != 9 || !cleanAppId.all { it in '0'..'9' }) return null
    if (cleanSecret.length != 32 || !cleanSecret.all { it in '0'..'9' || it in 'a'..'f' }) return null
    return QobuzCredentials(
        token = cleanToken,
        email = cleanEmail,
        appId = cleanAppId,
        appSecret = cleanSecret,
    )
}

/** Validates a Monochrome session token (`1234567890.XXXXXXXX.YYYYYYYY`); invalid -> null. */
internal fun sanitizeMonochromeSession(raw: String?): String? {
    val clean = raw?.trim().orEmpty()
    if (clean.isEmpty()) return null
    return clean.takeIf { MONOCHROME_SESSION_REGEX.matches(it) }
}

/**
 * Sanitizes every stored source section independently so one poisoned secret cannot block
 * configuring the remaining sources. The Deezer ARL is passed through trimmed.
 */
internal fun sanitizeSourceSecrets(
    qobuzToken: String?,
    qobuzEmail: String?,
    qobuzAppId: String?,
    qobuzAppSecret: String?,
    monochromeSession: String?,
    monochromeServersJson: String?,
    deezerArl: String?,
): SanitizedSourceSecrets {
    val warnings = ArrayList<String>()
    val anyQobuz =
        listOf(qobuzToken, qobuzEmail, qobuzAppId, qobuzAppSecret).any { !it.isNullOrBlank() }
    val qobuz = sanitizeQobuzCredentials(qobuzToken, qobuzEmail, qobuzAppId, qobuzAppSecret)
    if (anyQobuz && qobuz == null) {
        warnings.add("Qobuz: сохранённые учётные данные неполные и пропущены")
    }

    val rawSession = monochromeSession?.trim().orEmpty()
    val session = sanitizeMonochromeSession(rawSession).orEmpty()
    if (rawSession.isNotEmpty() && session.isEmpty()) {
        warnings.add("Monochrome: сохранённая сессия не соответствует формату и пропущена")
    }

    val rawServers = monochromeServersJson?.trim().orEmpty()
    val rawServerArray =
        if (rawServers.startsWith("[")) {
            runCatching { JSONArray(rawServers) }.getOrNull()
        } else {
            null
        }
    val servers = sanitizeRelayServersJson(rawServers)
    if (rawServers.isNotEmpty() && servers.isEmpty() && (rawServerArray == null || rawServerArray.length() > 0)) {
        warnings.add("Monochrome: сохранённый список relay-серверов очищен")
    } else if (rawServerArray != null && rawServerArray.length() > servers.size) {
        warnings.add("Monochrome: часть relay-серверов пропущена")
    }

    return SanitizedSourceSecrets(
        qobuzToken = qobuz?.token.orEmpty(),
        qobuzEmail = qobuz?.email.orEmpty(),
        qobuzAppId = qobuz?.appId.orEmpty(),
        qobuzAppSecret = qobuz?.appSecret.orEmpty(),
        monochromeSession = session,
        monochromeServersJson = toServersJson(servers),
        deezerArl = deezerArl?.trim().orEmpty(),
        warnings = warnings,
    )
}

internal fun deezerStatusLabel(status: SourcesStatus): String {
    val error = status.deezerError
    if (!error.isNullOrBlank()) return error
    if (!status.deezerLoggedIn) return "Не подключён — полные треки Deezer недоступны"
    val parts = ArrayList<String>()
    status.deezerName?.takeIf { it.isNotBlank() }?.let(parts::add)
    status.deezerOffer?.takeIf { it.isNotBlank() }?.let(parts::add)
    parts.add(if (status.deezerPremium) "FLAC" else "MP3 128")
    return "Вход выполнен: ${parts.joinToString(" · ")}"
}

internal fun qobuzStatusLabel(status: SourcesStatus): String {
    if (!status.qobuzConfigured) return "Не подключён"
    val email = status.qobuzEmail?.takeIf { it.isNotBlank() }
    return if (email != null) "Подключён: $email" else "Подключён"
}

internal fun monochromeStatusLabel(status: SourcesStatus): String {
    val count = status.monochromeServers.size
    val session = status.monochromeSessionConfigured
    if (session && count > 0) return "Сессия задана · $count relay-серверов"
    if (session) return "Сессия задана"
    if (count > 0) return "$count relay-серверов"
    return "По умолчанию нужна сессия или свой relay"
}

private val CASCADE_LABELS: Map<String, String> =
    mapOf(
        "relays" to "Lossless-релеи",
        "deezer" to "Deezer (полный)",
        "qobuz" to "Qobuz FLAC",
        "monochrome" to "Monochrome FLAC",
        "ytm" to "YouTube Music",
        "yt_video" to "YouTube видео",
        "soundcloud" to "SoundCloud",
        "bandcamp" to "Bandcamp",
        "jiosaavn" to "JioSaavn",
        "muzofond" to "Muzofond",
        "audius" to "Audius",
        "preview" to "Превью 30 с",
    )

/** Maps cascade stage ids to `(id, Russian label)` pairs, preserving the resolver order. */
internal fun cascadeLabels(order: List<String>): List<Pair<String, String>> =
    order.mapNotNull { raw ->
        val id = raw.trim()
        if (id.isEmpty()) null else id to (CASCADE_LABELS[id] ?: id)
    }

/** Android-dependent source settings helpers (secure storage + Rust core calls). */
internal object NativeSourcesCodec {
    private const val RESTORE_COOLDOWN_MS = 60_000L

    private val restoreLock = Any()
    private var lastRestoreRoute: String? = null
    private var lastRestoreAttemptMs: Long = 0L

    private fun secret(
        context: Context,
        key: String,
    ): String =
        runCatching { SecureSecretStore.get(context.applicationContext, key) }
            .getOrNull()
            ?.trim()
            .orEmpty()

    /** Reads all stored source secrets (trimmed) without validating them. */
    fun readStoredSecrets(context: Context): StoredSourceSecrets =
        StoredSourceSecrets(
            qobuzToken = secret(context, SourceSecrets.QOBUZ_TOKEN),
            qobuzEmail = secret(context, SourceSecrets.QOBUZ_EMAIL),
            qobuzAppId = secret(context, SourceSecrets.QOBUZ_APP_ID),
            qobuzAppSecret = secret(context, SourceSecrets.QOBUZ_APP_SECRET),
            monochromeSession = secret(context, SourceSecrets.MONOCHROME_SESSION),
            monochromeServers = secret(context, SourceSecrets.MONOCHROME_SERVERS),
            deezerArl = secret(context, SourceSecrets.DEEZER_ARL),
        )

    /** Persists the four Qobuz credentials returned by `qobuzLogin`/`qobuzLoginToken`. */
    fun persistQobuzCredentials(
        context: Context,
        credentials: QobuzCredentials,
        fallbackEmail: String,
    ) {
        val appContext = context.applicationContext
        SecureSecretStore.put(appContext, SourceSecrets.QOBUZ_TOKEN, credentials.token.trim())
        SecureSecretStore.put(
            appContext,
            SourceSecrets.QOBUZ_EMAIL,
            credentials.email.trim().ifEmpty { fallbackEmail.trim() },
        )
        SecureSecretStore.put(appContext, SourceSecrets.QOBUZ_APP_ID, credentials.appId.trim())
        SecureSecretStore.put(appContext, SourceSecrets.QOBUZ_APP_SECRET, credentials.appSecret.trim())
    }

    /**
     * Pushes stored credentials into the Rust registry after per-source sanitization.
     * Optional overrides replace the stored Monochrome fields (used by the settings save button).
     */
    suspend fun configureStoredSources(
        context: Context,
        core: OmniCore,
        monochromeSession: String? = null,
        monochromeServersJson: String? = null,
    ): Result<SanitizedSourceSecrets> {
        val raw = readStoredSecrets(context)
        val sanitized =
            sanitizeSourceSecrets(
                qobuzToken = raw.qobuzToken,
                qobuzEmail = raw.qobuzEmail,
                qobuzAppId = raw.qobuzAppId,
                qobuzAppSecret = raw.qobuzAppSecret,
                monochromeSession = monochromeSession ?: raw.monochromeSession,
                monochromeServersJson = monochromeServersJson ?: raw.monochromeServers,
                deezerArl = raw.deezerArl,
            )
        val result =
            core.sourcesConfigure(
                qobuzToken = sanitized.qobuzToken,
                qobuzEmail = sanitized.qobuzEmail,
                qobuzAppId = sanitized.qobuzAppId,
                qobuzAppSecret = sanitized.qobuzAppSecret,
                monochromeSession = sanitized.monochromeSession,
                monochromeServersJson = sanitized.monochromeServersJson,
                deezerArl = sanitized.deezerArl,
            )
        return result.fold(
            onSuccess = { Result.success<SanitizedSourceSecrets>(sanitized) },
            onFailure = { error -> Result.failure<SanitizedSourceSecrets>(error) },
        )
    }

    /**
     * Restores the Deezer session from a stored ARL when it is not logged in. Throttled per route
     * unless [force] is true so app resume / settings refresh cannot trigger network loops.
     */
    suspend fun restoreDeezerIfStored(
        context: Context,
        core: OmniCore,
        mode: String,
        socksPort: UShort?,
        force: Boolean = false,
    ): Boolean {
        val arl = readStoredSecrets(context).deezerArl
        if (arl.isEmpty()) return false
        val status = core.sourcesStatusJson().getOrNull()?.let(::parseStatus)
        if (status?.deezerLoggedIn == true) return true
        val routeKey = "$mode:$socksPort"
        val now = System.currentTimeMillis()
        synchronized(restoreLock) {
            if (!force &&
                routeKey == lastRestoreRoute &&
                now - lastRestoreAttemptMs < RESTORE_COOLDOWN_MS
            ) {
                return false
            }
            lastRestoreRoute = routeKey
            lastRestoreAttemptMs = now
        }
        return core.deezerLogin(arl, mode, socksPort).isSuccess
    }

    /**
     * Restores stored source credentials at app start: pushes all sanitized secrets into the Rust
     * registry and, when a Deezer ARL is saved, re-establishes the Deezer session best-effort.
     */
    suspend fun loadStoredSources(
        context: Context,
        core: OmniCore,
        mode: String,
        socksPort: UShort?,
    ): Result<Unit> {
        val configured = configureStoredSources(context, core)
        val sanitized =
            configured.getOrElse { error ->
                return Result.failure<Unit>(error)
            }
        if (sanitized.deezerArl.isNotEmpty()) {
            restoreDeezerIfStored(context, core, mode, socksPort)
        }
        return Result.success(Unit)
    }
}

private fun parseCascadeOrder(obj: JSONObject): List<String> {
    val array = obj.optJSONArray("cascade_order") ?: return DEFAULT_CASCADE_ORDER
    val out = ArrayList<String>(array.length())
    for (index in 0 until array.length()) {
        val value = array.optString(index, "").trim()
        if (value.isNotEmpty() && value != "null") out.add(value)
    }
    return if (out.isEmpty()) DEFAULT_CASCADE_ORDER else out
}

private fun parseStringList(array: JSONArray?): List<String> {
    if (array == null) return emptyList()
    val out = ArrayList<String>(array.length())
    for (index in 0 until array.length()) {
        val value = array.optString(index, "").trim()
        if (value.isNotEmpty() && value != "null") out.add(value)
    }
    return out
}

private fun JSONObject.objectOrNull(key: String): JSONObject? {
    if (!has(key) || isNull(key)) return null
    optJSONObject(key)?.let { return it }
    val raw = optString(key, "").trim()
    if (!raw.startsWith("{")) return null
    return runCatching { JSONObject(raw) }.getOrNull()
}

private fun JSONObject?.optBool(key: String): Boolean {
    val source = this ?: return false
    if (!source.has(key) || source.isNull(key)) return false
    val raw = source.opt(key) ?: return false
    return when (raw) {
        is Boolean -> raw
        is Number -> raw.toInt() != 0
        is String -> raw.trim().equals("true", ignoreCase = true) || raw.trim() == "1"
        else -> false
    }
}

private fun JSONObject.optBoolAny(vararg keys: String): Boolean {
    for (key in keys) {
        if (!has(key) || isNull(key)) continue
        val raw = opt(key) ?: continue
        return when (raw) {
            is Boolean -> raw
            is Number -> raw.toInt() != 0
            is String -> raw.trim().equals("true", ignoreCase = true) || raw.trim() == "1"
            else -> false
        }
    }
    return false
}

private fun JSONObject?.optIntValue(key: String): Int {
    val source = this ?: return 0
    if (!source.has(key) || source.isNull(key)) return 0
    val raw = source.opt(key) ?: return 0
    return when (raw) {
        is Number -> raw.toInt()
        is String -> raw.trim().toIntOrNull() ?: 0
        else -> 0
    }
}

private fun JSONObject?.optTextOrNull(key: String): String? {
    val source = this ?: return null
    if (!source.has(key) || source.isNull(key)) return null
    val text = source.optString(key, "").trim()
    return text.takeIf { it.isNotEmpty() && it != "null" }
}

private fun optLongAny(
    obj: JSONObject,
    vararg keys: String,
): Long {
    for (key in keys) {
        if (!obj.has(key) || obj.isNull(key)) continue
        val raw = obj.opt(key) ?: continue
        return when (raw) {
            is Number -> raw.toLong()
            is String -> raw.trim().toLongOrNull() ?: 0L
            else -> 0L
        }
    }
    return 0L
}

private fun optULongOrNull(
    obj: JSONObject,
    vararg keys: String,
): ULong? {
    for (key in keys) {
        if (!obj.has(key) || obj.isNull(key)) continue
        return optLongAny(obj, key).coerceAtLeast(0L).toULong()
    }
    return null
}
