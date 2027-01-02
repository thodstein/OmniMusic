package dev.thodstein.omnimusic.native

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NativeSourcesCodecTest {
    private val fullStatus =
        """
        {
          "cascade_order": ["relays", "deezer", "qobuz", "monochrome", "ytm", "yt_video", "soundcloud", "bandcamp", "jiosaavn", "muzofond", "audius", "preview"],
          "deezer": {
            "logged_in": true,
            "name": "Test User",
            "offer": "HIFI",
            "premium": true,
            "error": null
          },
          "qobuz": {
            "configured": true,
            "email": "user@example.test"
          },
          "monochrome": {
            "configured": true,
            "session_configured": true,
            "servers": ["https://relay-a.example.test", "https://relay-b.example.test"],
            "base_url": "https://tracks.monochrome.st"
          },
          "jiosaavn": {"enabled": true, "base_url": "https://www.jiosaavn.com"},
          "muzofond": {"enabled": true, "base_url": "https://muzofond.fm"},
          "audius": {"enabled": true, "base_url": "https://api.audius.co"},
          "soundcloud": {"enabled": true},
          "bandcamp": {"enabled": false},
          "relays": {"count": 3},
          "preview": {"enabled": true}
        }
        """.trimIndent()

    @Test
    fun parseStatusParsesFullPayload() {
        val status = parseStatus(fullStatus)
        assertEquals(DEFAULT_CASCADE_ORDER, status.cascadeOrder)
        assertEquals("preview", status.cascadeOrder.last())
        assertTrue(status.deezerLoggedIn)
        assertEquals("Test User", status.deezerName)
        assertEquals("HIFI", status.deezerOffer)
        assertTrue(status.deezerPremium)
        assertNull(status.deezerError)
        assertTrue(status.qobuzConfigured)
        assertEquals("user@example.test", status.qobuzEmail)
        assertTrue(status.monochromeConfigured)
        assertTrue(status.monochromeSessionConfigured)
        assertEquals(
            listOf("https://relay-a.example.test", "https://relay-b.example.test"),
            status.monochromeServers,
        )
        assertEquals("https://tracks.monochrome.st", status.monochromeBaseUrl)
        assertTrue(status.jiosaavnEnabled)
        assertEquals("https://www.jiosaavn.com", status.jiosaavnBaseUrl)
        assertTrue(status.muzofondEnabled)
        assertEquals("https://muzofond.fm", status.muzofondBaseUrl)
        assertTrue(status.audiusEnabled)
        assertEquals("https://api.audius.co", status.audiusBaseUrl)
        assertTrue(status.soundcloudEnabled)
        assertFalse(status.bandcampEnabled)
        assertEquals(3, status.relaysCount)
        assertTrue(status.previewEnabled)
    }

    @Test
    fun parseStatusHandlesPartialAndMalformedPayloads() {
        val empty = parseStatus("{}")
        assertEquals(DEFAULT_CASCADE_ORDER, empty.cascadeOrder)
        assertFalse(empty.deezerLoggedIn)
        assertFalse(empty.qobuzConfigured)
        assertFalse(empty.monochromeConfigured)
        assertEquals(emptyList<String>(), empty.monochromeServers)
        assertEquals(0, empty.relaysCount)

        val partial =
            """
            {
              "cascade_order": ["deezer", "preview"],
              "deezer": {"logged_in": false, "error": "ARL expired", "premium": false},
              "qobuz": {"configured": false},
              "monochrome": {"servers": ["https://relay.example.test"]},
              "relays": {"count": 1},
              "preview": {"enabled": false}
            }
            """.trimIndent()
        val partialStatus = parseStatus(partial)
        assertEquals(listOf("deezer", "preview"), partialStatus.cascadeOrder)
        assertEquals("ARL expired", partialStatus.deezerError)
        assertNull(partialStatus.deezerName)
        assertNull(partialStatus.qobuzEmail)
        assertEquals(listOf("https://relay.example.test"), partialStatus.monochromeServers)
        assertEquals(1, partialStatus.relaysCount)
        assertFalse(partialStatus.previewEnabled)

        for (malformed in listOf("", "   ", "not json", "[]", "null", """{"cascade_order": "oops"}""")) {
            val status = parseStatus(malformed)
            assertEquals(DEFAULT_CASCADE_ORDER, status.cascadeOrder)
            assertFalse(status.deezerLoggedIn)
            assertFalse(status.previewEnabled)
        }

        val wrongTypes =
            """
            {
              "cascade_order": ["", "  ", 42, "preview"],
              "deezer": "not-an-object",
              "qobuz": {"configured": "true", "email": 42},
              "monochrome": {"servers": "oops", "session_configured": 1},
              "relays": {"count": "7"},
              "preview": {"enabled": "true"}
            }
            """.trimIndent()
        val tolerant = parseStatus(wrongTypes)
        assertEquals(listOf("42", "preview"), tolerant.cascadeOrder)
        assertTrue(tolerant.qobuzConfigured)
        assertEquals("42", tolerant.qobuzEmail)
        assertTrue(tolerant.monochromeSessionConfigured)
        assertEquals(7, tolerant.relaysCount)
        assertTrue(tolerant.previewEnabled)
    }

    @Test
    fun parseStatusReadsStringifiedNestedObjects() {
        val padded =
            JSONObject()
                .put("cascade_order", JSONArray().put("qobuz").put("preview"))
                .put("deezer", JSONObject().put("logged_in", true).put("name", "Nested").toString())
                .put("preview", JSONObject().put("enabled", true).toString())
                .toString()
        val status = parseStatus(padded)
        assertEquals(listOf("qobuz", "preview"), status.cascadeOrder)
        assertTrue(status.deezerLoggedIn)
        assertEquals("Nested", status.deezerName)
        assertTrue(status.previewEnabled)
    }

    @Test
    fun cascadeLabelsKeepOrderWithPreviewLastAndRussianLabels() {
        val labels = cascadeLabels(DEFAULT_CASCADE_ORDER)
        assertEquals(DEFAULT_CASCADE_ORDER, labels.map { it.first })
        assertEquals("preview", labels.last().first)
        assertEquals("Превью 30 с", labels.last().second)
        assertEquals("Lossless-релеи", labels.first { it.first == "relays" }.second)
        assertEquals("Deezer (полный)", labels.first { it.first == "deezer" }.second)
        assertEquals("Qobuz FLAC", labels.first { it.first == "qobuz" }.second)
        assertEquals("Monochrome FLAC", labels.first { it.first == "monochrome" }.second)
        assertEquals("YouTube Music", labels.first { it.first == "ytm" }.second)
        assertEquals("JioSaavn", labels.first { it.first == "jiosaavn" }.second)
        assertEquals("Muzofond", labels.first { it.first == "muzofond" }.second)
        assertEquals("Audius", labels.first { it.first == "audius" }.second)
        assertFalse(labels.last().first == "audius")

        val withUnknown = cascadeLabels(listOf(" qobuz ", "", "custom_source"))
        assertEquals(listOf("qobuz" to "Qobuz FLAC", "custom_source" to "custom_source"), withUnknown)
    }

    @Test
    fun serversTextAndJsonRoundTripAndDedupe() {
        val parsed =
            parseServersText(
                "https://a.example.test\n https://b.example.test , https://a.example.test\r\n\nhttps://c.example.test",
            )
        assertEquals(
            listOf("https://a.example.test", "https://b.example.test", "https://c.example.test"),
            parsed,
        )
        assertEquals(emptyList<String>(), parseServersText("  \n , \r\n "))
        assertEquals("[]", toServersJson(emptyList()))
        val json =
            toServersJson(listOf(" https://a.example.test ", "", "https://b.example.test", "https://a.example.test"))
        assertEquals("""["https://a.example.test","https://b.example.test"]""", json)
        assertEquals(listOf("https://a.example.test", "https://b.example.test"), parseStoredServers(json))
        assertEquals(
            listOf("https://a.example.test", "https://b.example.test"),
            parseStoredServers("https://a.example.test\nhttps://b.example.test"),
        )
        assertEquals(emptyList<String>(), parseStoredServers(null))
        assertEquals(emptyList<String>(), parseStoredServers("   "))
    }

    @Test
    fun sourceSecretKeysMatchFlutterContract() {
        assertEquals("deezer.arl", SourceSecrets.DEEZER_ARL)
        assertEquals("qobuz.token", SourceSecrets.QOBUZ_TOKEN)
        assertEquals("qobuz.email", SourceSecrets.QOBUZ_EMAIL)
        assertEquals("qobuz.app_id", SourceSecrets.QOBUZ_APP_ID)
        assertEquals("qobuz.app_secret", SourceSecrets.QOBUZ_APP_SECRET)
        assertEquals("monochrome.session", SourceSecrets.MONOCHROME_SESSION)
        assertEquals("monochrome.servers", SourceSecrets.MONOCHROME_SERVERS)
        assertEquals(7, SourceSecrets.ALL.size)
        assertEquals(7, SourceSecrets.ALL.toSet().size)
        assertTrue(SourceSecrets.ALL.containsAll(SourceSecrets.QOBUZ_KEYS))
        assertEquals(4, SourceSecrets.QOBUZ_KEYS.size)
    }

    @Test
    fun statusLabelsDescribeDeezerQobuzAndMonochrome() {
        val status = parseStatus(fullStatus)
        val deezer = deezerStatusLabel(status)
        assertEquals("Вход выполнен: Test User · HIFI · FLAC", deezer)
        assertEquals(
            "Вход выполнен: Test User · MP3 128",
            deezerStatusLabel(SourcesStatus(deezerLoggedIn = true, deezerName = "Test User")),
        )

        val deezerError = deezerStatusLabel(SourcesStatus(deezerError = "ARL expired"))
        assertEquals("ARL expired", deezerError)
        assertEquals(
            "Не подключён — полные треки Deezer недоступны",
            deezerStatusLabel(SourcesStatus()),
        )

        assertEquals("Подключён: user@example.test", qobuzStatusLabel(status))
        assertEquals("Подключён", qobuzStatusLabel(SourcesStatus(qobuzConfigured = true)))
        assertEquals("Не подключён", qobuzStatusLabel(SourcesStatus()))

        assertEquals("Сессия задана · 2 relay-серверов", monochromeStatusLabel(status))
        assertEquals(
            "Сессия задана",
            monochromeStatusLabel(SourcesStatus(monochromeSessionConfigured = true)),
        )
        assertEquals(
            "1 relay-серверов",
            monochromeStatusLabel(SourcesStatus(monochromeServers = listOf("https://relay.example.test"))),
        )
        assertEquals(
            "По умолчанию нужна сессия или свой relay",
            monochromeStatusLabel(SourcesStatus()),
        )
    }

    @Test
    fun parseQobuzCredentialsRequiresTokenAndReadsSnakeCaseFields() {
        val credentials =
            parseQobuzCredentials(
                """{"token":"tok-123","email":"user@example.test","app_id":"123456789","app_secret":"0123456789abcdef0123456789abcdef"}""",
            )
        assertNotNull(credentials)
        assertEquals("tok-123", credentials!!.token)
        assertEquals("user@example.test", credentials.email)
        assertEquals("123456789", credentials.appId)
        assertEquals("0123456789abcdef0123456789abcdef", credentials.appSecret)

        assertNull(parseQobuzCredentials("not json"))
        assertNull(parseQobuzCredentials("""{"email":"user@example.test"}"""))
        val tokenOnly = parseQobuzCredentials("""{"token":"only"}""")
        assertNotNull(tokenOnly)
        assertEquals("", tokenOnly!!.email)
        assertEquals("", tokenOnly.appId)
        assertEquals("", tokenOnly.appSecret)
    }

    @Test
    fun parseNativeTracksJsonParsesSnakeCaseFieldsAndSourceHints() {
        val raw =
            """
            [
              {
                "id": "deezer:12345",
                "title": "Song",
                "artists": ["Artist A", "Artist B"],
                "album": "Album",
                "duration_ms": 215000,
                "isrc": "ISRC1",
                "is_explicit": true,
                "cover_url": "https://img.example.test/cover.jpg",
                "local_path": null,
                "youtube_id": "vid123",
                "cue_start_ms": null,
                "cue_end_ms": 42000,
                "source_hints": {"deezer": "12345", "youtube": "vid123", "bad": "https://stream.invalid/a"}
              },
              {"id": "missing-title"},
              {"id": "minimal", "title": "Minimal", "artists": []}
            ]
            """.trimIndent()
        val tracks = parseNativeTracksJson(raw)
        assertEquals(2, tracks.size)
        val first = tracks[0]
        assertEquals("deezer:12345", first.id)
        assertEquals("Song", first.title)
        assertEquals(listOf("Artist A", "Artist B"), first.artists)
        assertEquals("Album", first.album)
        assertEquals(215000L, first.durationMs.toLong())
        assertEquals("ISRC1", first.isrc)
        assertTrue(first.isExplicit)
        assertEquals("https://img.example.test/cover.jpg", first.coverUrl)
        assertNull(first.localPath)
        assertEquals("vid123", first.youtubeId)
        assertNull(first.cueStartMs)
        assertEquals(42000L, first.cueEndMs?.toLong())
        assertEquals(mapOf("deezer" to "12345", "youtube" to "vid123"), first.sourceHints)

        val minimal = tracks[1]
        assertEquals("minimal", minimal.id)
        assertEquals("Minimal", minimal.title)
        assertTrue(minimal.artists.isEmpty())
        assertEquals(0L, minimal.durationMs.toLong())
        assertFalse(minimal.isExplicit)
        assertTrue(minimal.sourceHints.isEmpty())

        assertTrue(parseNativeTracksJson("").isEmpty())
        assertTrue(parseNativeTracksJson("not json").isEmpty())
        assertTrue(parseNativeTracksJson("{}").isEmpty())
        assertTrue(parseNativeTracksJson("[null, 42]").isEmpty())
    }

    @Test
    fun sanitizeSourceSecretsDropsPoisonedSectionsIndependently() {
        val validSecret = "0123456789abcdef0123456789abcdef"
        val validSession = "1234567890.abcdefgh_1.zyxwvuts_2"
        val clean =
            sanitizeSourceSecrets(
                qobuzToken = "token-1",
                qobuzEmail = " user@example.test ",
                qobuzAppId = "123456789",
                qobuzAppSecret = validSecret,
                monochromeSession = validSession,
                monochromeServersJson = """["https://relay.example.test","https://relay.example.test","ftp://bad"]""",
                deezerArl = "  arl-value  ",
            )
        assertEquals("token-1", clean.qobuzToken)
        assertEquals("user@example.test", clean.qobuzEmail)
        assertEquals("123456789", clean.qobuzAppId)
        assertEquals(validSecret, clean.qobuzAppSecret)
        assertEquals(validSession, clean.monochromeSession)
        assertEquals("""["https://relay.example.test"]""", clean.monochromeServersJson)
        assertEquals("arl-value", clean.deezerArl)
        assertTrue(clean.warnings.isNotEmpty())

        val poisonedQobuz =
            sanitizeSourceSecrets(
                qobuzToken = "token-1",
                qobuzEmail = "user@example.test",
                qobuzAppId = "12345",
                qobuzAppSecret = validSecret,
                monochromeSession = "short",
                monochromeServersJson = "not-json",
                deezerArl = "arl",
            )
        assertEquals("", poisonedQobuz.qobuzToken)
        assertEquals("", poisonedQobuz.qobuzEmail)
        assertEquals("", poisonedQobuz.qobuzAppSecret)
        assertEquals("", poisonedQobuz.monochromeSession)
        assertEquals("[]", poisonedQobuz.monochromeServersJson)
        assertEquals("arl", poisonedQobuz.deezerArl)
        assertEquals(3, poisonedQobuz.warnings.size)

        val empty =
            sanitizeSourceSecrets(
                qobuzToken = "",
                qobuzEmail = null,
                qobuzAppId = "  ",
                qobuzAppSecret = null,
                monochromeSession = null,
                monochromeServersJson = "",
                deezerArl = " ",
            )
        assertEquals(SanitizedSourceSecrets(), empty)
        assertTrue(empty.warnings.isEmpty())
    }

    @Test
    fun sanitizeHelpersValidateQobuzSessionAndServerLimits() {
        assertNull(sanitizeQobuzCredentials("", "", "", ""))
        assertNull(sanitizeQobuzCredentials("token", "e", "12345678", "0123456789abcdef0123456789abcdef"))
        assertNull(sanitizeQobuzCredentials("token", "e", "123456789", "0123456789ABCDEF0123456789ABCDEF"))
        assertNull(sanitizeQobuzCredentials("bad token", "e", "123456789", "0123456789abcdef0123456789abcdef"))
        assertNotNull(
            sanitizeQobuzCredentials(
                " token ",
                " e ",
                " 123456789 ",
                " 0123456789abcdef0123456789abcdef ",
            ),
        )
        assertNull(sanitizeMonochromeSession(""))
        assertNull(sanitizeMonochromeSession("123456789.abcdefgh.zyxwvuts"))
        assertEquals(
            "1234567890.abcdefgh.zyxwvuts",
            sanitizeMonochromeSession(" 1234567890.abcdefgh.zyxwvuts "),
        )
        assertNull(sanitizeMonochromeSession("1234567890.abcdefgh.zyxwvuts.extra"))

        val servers = (1..12).map { "https://relay$it.example.test" } + listOf("ftp://bad", "https://bad url")
        val sanitized = sanitizeRelayServerList(servers)
        assertEquals(10, sanitized.size)
        assertEquals("https://relay1.example.test", sanitized.first())
        assertEquals("https://relay10.example.test", sanitized.last())
        assertTrue(sanitizeRelayServersJson("not-json").isEmpty())
        assertEquals(
            listOf("http://relay.example.test"),
            sanitizeRelayServersJson("""["http://relay.example.test", "javascript:alert(1)", 42]"""),
        )
        assertEquals(
            listOf("https://relay.example.test"),
            sanitizeRelayServerList(parseStoredServers("https://relay.example.test\nftp://bad")),
        )
    }
}
