package dev.thodstein.omnimusic.native

import dev.thodstein.omnimusic.core.NativeTrack
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NativeAccountsCodecTest {
    private fun track(
        id: String,
        hints: Map<String, String> = emptyMap(),
        youtubeId: String? = null,
    ): NativeTrack =
        NativeTrack(
            id = id,
            title = "Title $id",
            artists = listOf("Artist"),
            album = null,
            durationMs = 0uL,
            isrc = null,
            isExplicit = false,
            coverUrl = null,
            localPath = null,
            youtubeId = youtubeId,
            cueStartMs = null,
            cueEndMs = null,
            sourceHints = hints,
        )

    // ---- Accounts status / profiles --------------------------------------------------------

    @Test
    fun parseAccountsStatusReadsBothProviders() {
        val raw =
            """
            {
              "spotify": {
                "configured": true,
                "display_name": "Test Listener",
                "user_id": "sp-user-1",
                "error": null
              },
              "youtube": {
                "configured": true,
                "name": "Channel Name",
                "photo_url": "https://yt3.example.test/photo.jpg",
                "error": "YouTube: token expired"
              }
            }
            """.trimIndent()
        val status = parseAccountsStatus(raw)
        assertTrue(status.spotify.configured)
        assertEquals("Test Listener", status.spotify.displayName)
        assertEquals("sp-user-1", status.spotify.userId)
        assertNull(status.spotify.error)
        assertTrue(status.youtube.configured)
        assertEquals("Channel Name", status.youtube.name)
        assertEquals("https://yt3.example.test/photo.jpg", status.youtube.photoUrl)
        assertEquals("YouTube: token expired", status.youtube.error)
    }

    @Test
    fun parseAccountsStatusFallsBackOnPartialAndMalformedPayloads() {
        val empty = parseAccountsStatus(null)
        assertFalse(empty.spotify.configured)
        assertFalse(empty.youtube.configured)
        assertNull(empty.spotify.displayName)
        assertNull(empty.youtube.name)

        val blank = parseAccountsStatus("   ")
        assertFalse(blank.spotify.configured)

        val broken = parseAccountsStatus("{\"spotify\": ")
        assertFalse(broken.spotify.configured)

        val partial = parseAccountsStatus("{\"spotify\":{\"configured\":true},\"youtube\":null}")
        assertTrue(partial.spotify.configured)
        assertNull(partial.spotify.displayName)
        assertFalse(partial.youtube.configured)

        val stringBooleans = parseAccountsStatus("{\"spotify\":{\"configured\":\"true\"}}")
        assertTrue(stringBooleans.spotify.configured)
    }

    @Test
    fun parseProfilesReadsRequiredFieldsOnly() {
        val spotify = parseSpotifyProfile("{\"id\":\"abc\",\"display_name\":\"Name\",\"email\":\"a@b.c\"}")
        assertNotNull(spotify)
        assertEquals("abc", spotify!!.id)
        assertEquals("Name", spotify.displayName)
        assertEquals("a@b.c", spotify.email)
        assertNull(spotify.imageUrl)

        assertNull(parseSpotifyProfile("{\"display_name\":\"No id\"}"))
        assertNull(parseSpotifyProfile("not json"))

        val youtube = parseYoutubeProfile("{\"name\":\"YT Name\",\"photo_url\":\"https://p.test/a.jpg\"}")
        assertNotNull(youtube)
        assertEquals("YT Name", youtube!!.name)
        assertEquals("https://p.test/a.jpg", youtube.photoUrl)
        assertNull(parseYoutubeProfile("{\"photo_url\":\"only\"}"))
    }

    // ---- Playlists / Flow tuners ------------------------------------------------------------

    @Test
    fun parseRemotePlaylistsHandlesDeezerSpotifyAndYouTubeShapes() {
        val raw =
            """
            [
              {"id":"111","title":"Deezer Mix","description":"desc","track_count":12,"owner":"me","public":true},
              {"id":"sp1","name":"Spotify Mix","description":null,"track_count":5,"owner":"owner","cover_url":"https://i.test/c.jpg"},
              {"id":"yt1","name":"YT Mix"},
              {"name":"no id"},
              {"id":"bad"}
            ]
            """.trimIndent()
        val playlists = parseRemotePlaylists(raw)
        assertEquals(3, playlists.size)

        val deezer = playlists[0]
        assertEquals("111", deezer.id)
        assertEquals("Deezer Mix", deezer.name)
        assertEquals("desc", deezer.description)
        assertEquals(12, deezer.trackCount)
        assertEquals("me", deezer.owner)
        assertEquals(true, deezer.publicPlaylist)

        val spotify = playlists[1]
        assertEquals("sp1", spotify.id)
        assertEquals("Spotify Mix", spotify.name)
        assertNull(spotify.description)
        assertEquals(5, spotify.trackCount)
        assertEquals("https://i.test/c.jpg", spotify.coverUrl)
        assertNull(spotify.publicPlaylist)

        val youtube = playlists[2]
        assertEquals("yt1", youtube.id)
        assertNull(youtube.trackCount)
        assertNull(youtube.publicPlaylist)
    }

    @Test
    fun parseRemotePlaylistsRejectsNonArraysAndGarbage() {
        assertTrue(parseRemotePlaylists(null).isEmpty())
        assertTrue(parseRemotePlaylists("").isEmpty())
        assertTrue(parseRemotePlaylists("{}").isEmpty())
        assertTrue(parseRemotePlaylists("[not json").isEmpty())
        assertTrue(parseRemotePlaylists("[]").isEmpty())
    }

    @Test
    fun parseDeezerFlowTunersSkipsMalformedEntries() {
        val raw =
            """
            [
              {"id":"tuner_a","title":"Chill"},
              {"id":"tuner_b","title":"Energy"},
              {"id":"tuner_c"},
              {"title":"No id"}
            ]
            """.trimIndent()
        val tuners = parseDeezerFlowTuners(raw)
        assertEquals(2, tuners.size)
        assertEquals("tuner_a", tuners[0].id)
        assertEquals("Chill", tuners[0].title)
        assertEquals("tuner_b", tuners[1].id)
        assertTrue(parseDeezerFlowTuners("{\"id\":\"x\"}").isEmpty())
        assertTrue(parseDeezerFlowTuners(null).isEmpty())
    }

    // ---- Service playlist import ------------------------------------------------------------

    @Test
    fun parseServicePlaylistImportIncludesTracks() {
        val raw =
            """
            {
              "service": "spotify",
              "kind": "playlist",
              "id": "37i9dQZF1DXcBWIGoYBM5M",
              "name": "Today Top Hits",
              "owner": "Spotify",
              "description": "Daily hits",
              "cover_url": "https://i.test/cover.jpg",
              "tracks": [
                {
                  "id": "track-1",
                  "title": "First Song",
                  "artists": ["Artist A", "Artist B"],
                  "album": "Album",
                  "duration_ms": 210000,
                  "isrc": "US1234567890",
                  "is_explicit": false,
                  "cover_url": "https://i.test/t.jpg",
                  "local_path": null,
                  "youtube_id": null,
                  "cue_start_ms": null,
                  "cue_end_ms": null,
                  "source_hints": {"spotify": "abc123"}
                },
                {
                  "id": "track-2",
                  "title": "Second Song",
                  "artists": ["Artist C"],
                  "duration_ms": 180000,
                  "source_hints": {"spotify": "def456"}
                }
              ]
            }
            """.trimIndent()
        val imported = parseServicePlaylistImport(raw)
        assertNotNull(imported)
        assertEquals("spotify", imported!!.service)
        assertEquals("playlist", imported.kind)
        assertEquals("37i9dQZF1DXcBWIGoYBM5M", imported.id)
        assertEquals("Today Top Hits", imported.name)
        assertEquals("Spotify", imported.owner)
        assertEquals("Daily hits", imported.description)
        assertEquals("https://i.test/cover.jpg", imported.coverUrl)
        assertEquals(2, imported.tracks.size)
        assertEquals("First Song", imported.tracks[0].title)
        assertEquals(listOf("Artist A", "Artist B"), imported.tracks[0].artists)
        assertEquals("abc123", imported.tracks[0].sourceHints["spotify"])
        assertEquals("Second Song", imported.tracks[1].title)
    }

    @Test
    fun parseServicePlaylistImportRejectsIncompletePayloads() {
        assertNull(parseServicePlaylistImport(null))
        assertNull(parseServicePlaylistImport("[]"))
        assertNull(parseServicePlaylistImport("{\"kind\":\"playlist\"}"))
        assertNull(parseServicePlaylistImport("{\"service\":\"spotify\"}"))
        val noTracks =
            parseServicePlaylistImport("{\"service\":\"deezer\",\"kind\":\"track\",\"id\":\"1\",\"name\":\"One\"}")
        assertNotNull(noTracks)
        assertTrue(noTracks!!.tracks.isEmpty())
        assertEquals("deezer", noTracks.service)
    }

    @Test
    fun parseDetectedServiceLinkAndDisplayNames() {
        val link =
            parseDetectedServiceLink(
                "{\"service\":\"apple_music\",\"kind\":\"playlist\",\"id\":\"pl.123\",\"storefront\":\"us\"}",
            )
        assertNotNull(link)
        assertEquals("apple_music", link!!.service)
        assertEquals("playlist", link.kind)
        assertEquals("pl.123", link.id)
        assertEquals("us", link.storefront)

        val noStorefront =
            parseDetectedServiceLink("{\"service\":\"tidal\",\"kind\":\"track\",\"id\":\"42\",\"storefront\":null}")
        assertNotNull(noStorefront)
        assertNull(noStorefront!!.storefront)

        assertNull(parseDetectedServiceLink(null))
        assertNull(parseDetectedServiceLink("not a json"))
        assertNull(parseDetectedServiceLink("{\"kind\":\"playlist\"}"))

        assertEquals("Spotify", serviceDisplayName("spotify"))
        assertEquals("Apple Music", serviceDisplayName("apple_music"))
        assertEquals("Deezer", serviceDisplayName("deezer"))
        assertEquals("Tidal", serviceDisplayName("tidal"))
        assertEquals("Amazon Music", serviceDisplayName("amazon_music"))
        assertEquals("unknown", serviceDisplayName("unknown"))
    }

    // ---- Secrets / URLs / ids ---------------------------------------------------------------

    @Test
    fun validateAccountSecretMirrorsRustRules() {
        assertEquals(SecretValidation.Empty, validateAccountSecret(null))
        assertEquals(SecretValidation.Empty, validateAccountSecret("   "))
        assertEquals(SecretValidation.Valid("sp_dc_value-123"), validateAccountSecret("  sp_dc_value-123  "))
        assertEquals(
            SecretValidation.Invalid(SecretInvalidReason.WHITESPACE_OR_CONTROL),
            validateAccountSecret("has space"),
        )
        assertEquals(
            SecretValidation.Invalid(SecretInvalidReason.WHITESPACE_OR_CONTROL),
            validateAccountSecret("line\nbreak"),
        )
        assertEquals(
            SecretValidation.Invalid(SecretInvalidReason.TOO_LONG),
            validateAccountSecret("a".repeat(MAX_ACCOUNT_SECRET_LENGTH + 1)),
        )
        assertEquals(
            SecretValidation.Valid("b".repeat(MAX_ACCOUNT_SECRET_LENGTH)),
            validateAccountSecret("b".repeat(MAX_ACCOUNT_SECRET_LENGTH)),
        )
    }

    @Test
    fun sanitizeAccountSecretDropsInvalidValues() {
        assertEquals("", sanitizeAccountSecret(null))
        assertEquals("", sanitizeAccountSecret("bad value"))
        assertEquals("goodValue", sanitizeAccountSecret(" goodValue "))
    }

    @Test
    fun normalizeCookieHeaderKeepsCookiePairsAndRejectsControlCharacters() {
        assertEquals(
            "SAPISID=abc; HSID=def",
            normalizeCookieHeader("  SAPISID=abc; HSID=def  "),
        )
        assertNull(normalizeCookieHeader(""))
        assertNull(normalizeCookieHeader("   "))
        assertNull(normalizeCookieHeader("SAPISID=abc\r\nX-Injected: 1"))
    }

    @Test
    fun validateHttpUrlKeepsOnlyHttpUrls() {
        assertEquals("https://cdn.example.test/canvas.mp4", validateHttpUrl(" https://cdn.example.test/canvas.mp4 "))
        assertEquals("http://cdn.example.test/a.mp4", validateHttpUrl("http://cdn.example.test/a.mp4"))
        assertNull(validateHttpUrl(null))
        assertNull(validateHttpUrl(""))
        assertNull(validateHttpUrl("file:///etc/passwd"))
        assertNull(validateHttpUrl("javascript:alert(1)"))
        assertNull(validateHttpUrl("https://example.test/a b.mp4"))
        assertNull(validateHttpUrl("https://example.test/a\nb.mp4"))
    }

    @Test
    fun remoteHintIdAndYoutubeVideoIdAreSanitized() {
        val deezer = track("canon", hints = mapOf("deezer" to " 12345 "))
        assertEquals("12345", remoteHintId(deezer, "deezer"))
        assertNull(remoteHintId(deezer, "spotify"))

        val urlHint = track("canon", hints = mapOf("deezer" to "https://deezer.com/track/1"))
        assertNull(remoteHintId(urlHint, "deezer"))

        val blankHint = track("canon", hints = mapOf("deezer" to "   "))
        assertNull(remoteHintId(blankHint, "deezer"))

        val withYoutubeId = track("canon", youtubeId = "vid123")
        assertEquals("vid123", youtubeVideoId(withYoutubeId))

        val withYoutubeHint = track("canon", hints = mapOf("youtube" to "vid456"))
        assertEquals("vid456", youtubeVideoId(withYoutubeHint))

        val noVideo = track("canon", hints = mapOf("youtube" to "https://youtube.com/watch?v=1"))
        assertNull(youtubeVideoId(noVideo))
    }

    @Test
    fun sanitizeRemoteIdsDeduplicatesAndDropsInvalidEntries() {
        val ids =
            sanitizeRemoteIds(
                listOf(" 1 ", "2", "1", "", "   ", "has space", "x".repeat(129), "3"),
            )
        assertEquals(listOf("1", "2", "3"), ids)
    }

    // ---- Cookie helpers ---------------------------------------------------------------------

    @Test
    fun extractCookieValueParsesCookieHeaders() {
        val header = "arl=abc123; sp_dc=\"quoted\"; SAPISID=sapi; empty="
        assertEquals("abc123", extractCookieValue(header, "arl"))
        assertEquals("quoted", extractCookieValue(header, "sp_dc"))
        assertEquals("sapi", extractCookieValue(header, "sapisid"))
        assertNull(extractCookieValue(header, "empty"))
        assertNull(extractCookieValue(header, "missing"))
        assertNull(extractCookieValue(null, "arl"))
        assertNull(extractCookieValue("no-equals", "arl"))
    }

    @Test
    fun mergeCookieHeadersLetsLaterSourcesOverrideNames() {
        val merged = mergeCookieHeaders("SID=old; HSID=keep", "SID=new; SAPISID=sapi")
        assertEquals("SID=new; HSID=keep; SAPISID=sapi", merged)
        assertEquals("", mergeCookieHeaders(null, ""))
    }

    @Test
    fun buildYoutubeCookieHeaderRequiresSapisid() {
        val withSapisid =
            buildYoutubeCookieHeader(
                youtubeCookie = "SID=yt; HSID=yt",
                googleCookie = "SAPISID=sapi; __Secure-3PAPISID=papi",
            )
        assertNotNull(withSapisid)
        assertTrue(withSapisid!!.contains("SAPISID=sapi"))
        assertTrue(withSapisid.contains("SID=yt"))

        val onlyThreePapi = buildYoutubeCookieHeader("__Secure-3PAPISID=papi", null)
        assertNotNull(onlyThreePapi)

        assertNull(buildYoutubeCookieHeader("SID=yt; HSID=yt", null))
        assertNull(buildYoutubeCookieHeader(null, null))
    }

    @Test
    fun decodeJavascriptResultAndExtractQobuzToken() {
        assertEquals("plain", decodeJavascriptResult("\"plain\""))
        assertEquals("{\"token\":\"t\"}", decodeJavascriptResult("\"{\\\"token\\\":\\\"t\\\"}\""))
        assertNull(decodeJavascriptResult("null"))
        assertNull(decodeJavascriptResult(""))
        assertNull(decodeJavascriptResult(null))

        assertEquals(
            "raw-token-123",
            extractQobuzToken(decodeJavascriptResult("\"raw-token-123\"")),
        )
        assertEquals(
            "json-token",
            extractQobuzToken(decodeJavascriptResult("\"{\\\"token\\\":\\\"json-token\\\"}\"")),
        )
        assertEquals(
            "user-auth",
            extractQobuzToken("{\"user_auth_token\":\"user-auth\"}"),
        )
        assertEquals("auth-token", extractQobuzToken("{\"auth_token\":\"auth-token\"}"))
        assertNull(extractQobuzToken(null))
        assertNull(extractQobuzToken(""))
        assertNull(extractQobuzToken("{\"other\":\"value\"}"))
        assertNull(extractQobuzToken("has space"))
        assertNull(extractQobuzToken("x".repeat(600)))
    }

    // ---- Seeds / charts ---------------------------------------------------------------------

    @Test
    fun selectSpotifySeedsCollectsDistinctHintIds() {
        val hints =
            listOf(
                mapOf("deezer" to "111"),
                mapOf("spotify" to "sp1"),
                mapOf("spotify" to " sp1 "),
                mapOf("spotify" to "sp2", "youtube" to "yt"),
                mapOf("spotify" to "has space"),
                mapOf("spotify" to "sp3"),
            )
        assertEquals(listOf("sp1", "sp2", "sp3"), selectSpotifySeeds(hints, maxSeeds = 5))
        assertEquals(listOf("sp1", "sp2"), selectSpotifySeeds(hints, maxSeeds = 2))
        assertTrue(selectSpotifySeeds(emptyList()).isEmpty())
        assertTrue(selectSpotifySeeds(hints, maxSeeds = 0).isEmpty())
        assertEquals(
            listOf("d1"),
            selectSpotifySeeds(listOf(mapOf("deezer" to "d1")), hintKey = "deezer"),
        )
    }

    @Test
    fun chartsPreferencesAreNormalized() {
        assertEquals(CHARTS_PROVIDER_DEEZER, normalizeChartsProvider(null))
        assertEquals(CHARTS_PROVIDER_DEEZER, normalizeChartsProvider("unknown"))
        assertEquals(CHARTS_PROVIDER_DEEZER, normalizeChartsProvider("deezer"))
        assertEquals(CHARTS_PROVIDER_APPLE, normalizeChartsProvider("apple"))
        assertEquals(CHARTS_PROVIDER_APPLE, normalizeChartsProvider(" Apple "))

        assertEquals("DE", normalizeChartsCountry("de"))
        assertEquals("US", normalizeChartsCountry(" us "))
        assertNull(normalizeChartsCountry(""))
        assertNull(normalizeChartsCountry(null))
        assertNull(normalizeChartsCountry("DEU"))
        assertNull(normalizeChartsCountry("D1"))
    }

    // ---- Microphone recognition -------------------------------------------------------------

    @Test
    fun parseMicFingerprintReadsFingerprintAndDuration() {
        val parsed = parseMicFingerprint("{\"fingerprint\":\"AQADtEmi\",\"duration_s\":9}")
        assertNotNull(parsed)
        assertEquals("AQADtEmi", parsed!!.fingerprint)
        assertEquals(9, parsed.durationS)
        assertNull(parseMicFingerprint("{\"fingerprint\":\"AQAD\",\"duration_s\":0}"))
        assertNull(parseMicFingerprint("{\"duration_s\":5}"))
        assertNull(parseMicFingerprint("not json"))
        assertNull(parseMicFingerprint(null))
    }

    @Test
    fun parseAcoustidMatchesSortsByScoreAndFormatsLabels() {
        val raw =
            """
            [
              {"recording_id":"r1","title":"Low Score","artists":["A"],"score":0.42,"release":null},
              {"recording_id":"r2","title":"High Score","artists":["Artist X","Artist Y"],"score":0.96,"release":"Album Z"},
              {"recording_id":"r3","title":"Mid Score","artists":[],"score":"0.70"}
            ]
            """.trimIndent()
        val matches = parseAcoustidMatches(raw)
        assertEquals(3, matches.size)
        assertEquals("High Score", matches[0].title)
        assertEquals("r2", matches[0].recordingId)
        assertEquals(listOf("Artist X", "Artist Y"), matches[0].artists)
        assertEquals("Album Z", matches[0].release)
        assertEquals(96, matches[0].scorePercent)
        assertEquals("High Score — Artist X, Artist Y", matches[0].label)
        assertEquals("Mid Score", matches[1].label)
        assertEquals(70, matches[1].scorePercent)
        assertEquals("Low Score — A", matches[2].label)

        val best = bestAcoustidMatch(matches)
        assertNotNull(best)
        assertEquals("High Score", best!!.title)
        assertNull(bestAcoustidMatch(emptyList()))
        assertTrue(parseAcoustidMatches(null).isEmpty())
        assertTrue(parseAcoustidMatches("{}").isEmpty())
        assertTrue(parseAcoustidMatches("[not json").isEmpty())
    }

    @Test
    fun micByteMathAndRecordingState() {
        assertEquals(44_100 * 2 * 10, micMaxBytes(44_100, 10))
        assertEquals(0, micMaxBytes(44_100, 0))
        assertEquals(0, micMaxBytes(0, 10))

        assertEquals(0.0, micRecordedSeconds(0, 44_100), 0.0001)
        assertEquals(1.0, micRecordedSeconds(44_100 * 2, 44_100), 0.0001)
        assertEquals(0.0, micRecordedSeconds(100, 0), 0.0001)

        val started = micRecordingState(recordedBytes = 0, sampleRate = 44_100, maxSeconds = 10)
        assertEquals(MicRecognizePhase.RECORDING, started.phase)
        assertEquals(10, started.remainingSeconds)
        assertEquals(0f, started.progress, 0.0001f)
        assertTrue(started.isRecording)
        assertTrue(started.isBusy)

        val halfway = micRecordingState(recordedBytes = 44_100 * 2 * 5, sampleRate = 44_100, maxSeconds = 10)
        assertEquals(MicRecognizePhase.RECORDING, halfway.phase)
        assertEquals(5, halfway.remainingSeconds)
        assertEquals(0.5f, halfway.progress, 0.001f)

        val finished = micRecordingState(recordedBytes = 44_100 * 2 * 10, sampleRate = 44_100, maxSeconds = 10)
        assertEquals(MicRecognizePhase.PROCESSING, finished.phase)
        assertEquals(0, finished.remainingSeconds)
        assertEquals(1f, finished.progress, 0.0001f)
        assertFalse(finished.isRecording)
        assertTrue(finished.isBusy)

        val overrun = micRecordingState(recordedBytes = 44_100 * 2 * 20, sampleRate = 44_100, maxSeconds = 10)
        assertEquals(MicRecognizePhase.PROCESSING, overrun.phase)
        assertEquals(1f, overrun.progress, 0.0001f)

        val idle = MicRecognizeState()
        assertEquals(MicRecognizePhase.IDLE, idle.phase)
        assertFalse(idle.isBusy)
    }

    // ---- WebView login policy ---------------------------------------------------------------

    @Test
    fun webLoginAllowedHostBlocksForeignHosts() {
        assertTrue(webLoginAllowedHost(WebLoginTarget.DEEZER, "www.deezer.com"))
        assertTrue(webLoginAllowedHost(WebLoginTarget.DEEZER, "accounts.google.com"))
        assertFalse(webLoginAllowedHost(WebLoginTarget.DEEZER, "evil.example.test"))
        assertFalse(webLoginAllowedHost(WebLoginTarget.DEEZER, null))
        assertFalse(webLoginAllowedHost(WebLoginTarget.DEEZER, ""))
        assertFalse(webLoginAllowedHost(WebLoginTarget.DEEZER, "deezer.com.evil.test"))
        assertFalse(webLoginAllowedHost(WebLoginTarget.DEEZER, "notdeezer.com"))

        assertTrue(webLoginAllowedHost(WebLoginTarget.QOBUZ, "play.qobuz.com"))
        assertFalse(webLoginAllowedHost(WebLoginTarget.QOBUZ, "evil.test"))

        assertTrue(webLoginAllowedHost(WebLoginTarget.SPOTIFY, "accounts.spotify.com"))
        assertTrue(webLoginAllowedHost(WebLoginTarget.SPOTIFY, "open.spotify.com"))
        assertFalse(webLoginAllowedHost(WebLoginTarget.SPOTIFY, "evil.test"))

        assertTrue(webLoginAllowedHost(WebLoginTarget.YOUTUBE, "music.youtube.com"))
        assertTrue(webLoginAllowedHost(WebLoginTarget.YOUTUBE, "accounts.google.com"))
        assertFalse(webLoginAllowedHost(WebLoginTarget.YOUTUBE, "evil.test"))
        assertFalse(webLoginAllowedHost(WebLoginTarget.YOUTUBE, "file:///etc/passwd"))
    }

    @Test
    fun webLoginStartUrlsAreHttpsAndInsideTheAllowlist() {
        for (target in WebLoginTarget.entries) {
            val url = webLoginStartUrl(target)
            assertTrue(url.startsWith("https://"))
            val host = url.substringAfter("https://").substringBefore('/').substringBefore('?')
            assertTrue("$target host $host must be allowed", webLoginAllowedHost(target, host))
            assertTrue("$target start url must pass the URL policy", isAllowedWebLoginUrl(url, target))
        }
        assertTrue(webLoginStartUrl(WebLoginTarget.YOUTUBE).contains("music.youtube.com"))
        assertTrue(webLoginStartUrl(WebLoginTarget.DEEZER).contains("deezer.com/login"))
    }

    @Test
    fun isAllowedWebLoginUrlRequiresHttpsAndAllowlistedHost() {
        assertTrue(isAllowedWebLoginUrl("https://accounts.spotify.com/login", WebLoginTarget.SPOTIFY))
        assertTrue(isAllowedWebLoginUrl("https://open.spotify.com/?x=1", WebLoginTarget.SPOTIFY))
        assertTrue(isAllowedWebLoginUrl("https://www.deezer.com/login", WebLoginTarget.DEEZER))
        assertTrue(isAllowedWebLoginUrl("https://accounts.google.com:443/ServiceLogin", WebLoginTarget.YOUTUBE))
        assertTrue(isAllowedWebLoginUrl("HTTPS://music.youtube.com/", WebLoginTarget.YOUTUBE))
        assertTrue(isAllowedWebLoginUrl("https://play.qobuz.com/login", WebLoginTarget.QOBUZ))
        assertTrue(isAllowedWebLoginUrl("https://www.google.com/accounts", WebLoginTarget.DEEZER))

        // Scheme downgrade and non-web schemes are rejected.
        assertFalse(isAllowedWebLoginUrl("http://accounts.spotify.com/login", WebLoginTarget.SPOTIFY))
        assertFalse(isAllowedWebLoginUrl("http://play.qobuz.com/login", WebLoginTarget.QOBUZ))
        assertFalse(isAllowedWebLoginUrl("file:///etc/passwd", WebLoginTarget.DEEZER))
        assertFalse(isAllowedWebLoginUrl("javascript:alert(1)", WebLoginTarget.SPOTIFY))
        assertFalse(isAllowedWebLoginUrl("content://deezer.com/track/1", WebLoginTarget.DEEZER))
        assertFalse(isAllowedWebLoginUrl("intent://accounts.google.com/#Intent;end", WebLoginTarget.YOUTUBE))
        assertFalse(isAllowedWebLoginUrl("data:text/html,<script>", WebLoginTarget.SPOTIFY))

        // Foreign hosts, lookalikes and hosts hidden in path/query are rejected.
        assertFalse(isAllowedWebLoginUrl("https://evil.example.test/", WebLoginTarget.SPOTIFY))
        assertFalse(isAllowedWebLoginUrl("https://spotify.com.evil.test/", WebLoginTarget.SPOTIFY))
        assertFalse(
            isAllowedWebLoginUrl("https://evil.test/https://accounts.spotify.com", WebLoginTarget.SPOTIFY),
        )
        assertFalse(isAllowedWebLoginUrl("https://evil.example.test/", WebLoginTarget.QOBUZ))

        // Embedded userinfo, non-default port, backslash and malformed URLs are rejected.
        assertFalse(isAllowedWebLoginUrl("https://user@accounts.spotify.com/", WebLoginTarget.SPOTIFY))
        assertFalse(isAllowedWebLoginUrl("https://accounts.spotify.com@evil.test/", WebLoginTarget.SPOTIFY))
        assertFalse(isAllowedWebLoginUrl("https://accounts.spotify.com:8443/", WebLoginTarget.SPOTIFY))
        assertFalse(isAllowedWebLoginUrl("https://accounts.spotify.com\\@evil.test/", WebLoginTarget.SPOTIFY))
        assertFalse(isAllowedWebLoginUrl("https://", WebLoginTarget.SPOTIFY))
        assertFalse(isAllowedWebLoginUrl("", WebLoginTarget.SPOTIFY))
        assertFalse(isAllowedWebLoginUrl(null, WebLoginTarget.SPOTIFY))
        assertFalse(isAllowedWebLoginUrl(" https://accounts.spotify.com/a b ", WebLoginTarget.SPOTIFY))
    }

    // ---- Rejected WebView candidates --------------------------------------------------------

    @Test
    fun loginCandidateSignatureIsStableAndHidesTheSecret() {
        val signature = loginCandidateSignature("spotify", "sp_dc_secret", "sp_key_secret")
        assertEquals(signature, loginCandidateSignature("spotify", "sp_dc_secret", "sp_key_secret"))
        assertEquals(64, signature.length)
        assertTrue(signature.all { it in '0'..'9' || it in 'a'..'f' })
        assertFalse(signature.contains("secret"))
        assertNotEquals(signature, loginCandidateSignature("spotify", "sp_dc_secret", "other"))
        assertNotEquals(signature, loginCandidateSignature("deezer", "sp_dc_secret", "sp_key_secret"))
        // Part boundaries are part of the signature (no delimiter ambiguity).
        assertNotEquals(loginCandidateSignature("ab", "c"), loginCandidateSignature("a", "bc"))
    }

    @Test
    fun rejectedSecretGuardSkipsTheSameCandidateUntilItChanges() {
        val guard = RejectedSecretGuard()
        val first = loginCandidateSignature("deezer", "arl-1")
        val second = loginCandidateSignature("deezer", "arl-2")

        assertTrue(guard.shouldAttempt(first))
        guard.markRejected(first)
        assertFalse(guard.shouldAttempt(first))
        assertTrue(guard.shouldAttempt(second))

        guard.markRejected(second)
        assertFalse(guard.shouldAttempt(second))
        assertTrue(guard.shouldAttempt(first))

        guard.reset()
        assertTrue(guard.shouldAttempt(second))
        assertTrue(guard.shouldAttempt(first))
    }

    // ---- Local import deduplication ---------------------------------------------------------

    @Test
    fun trackSourceHintsNormalizeKeysAndDropUnsafeValues() {
        val keys =
            trackSourceKeys(
                mapOf(
                    " Deezer " to " 123 ",
                    "spotify" to "https://open.spotify.com/track/x",
                    "youtube" to "",
                    "bad key" to "1",
                    "apple" to "has space",
                    "deezer" to "123",
                ),
                youtubeId = "vid789",
            )
        assertEquals(
            listOf(
                TrackSourceKey("deezer", "123"),
                TrackSourceKey("youtube", "vid789"),
            ),
            keys,
        )

        val hints =
            trackSourceHints(
                mapOf("Deezer" to " 123 ", "spotify" to "sp1", "broken" to "a://b"),
                youtubeId = "vid789",
            )
        assertEquals(mapOf("deezer" to "123", "spotify" to "sp1", "youtube" to "vid789"), hints)

        assertTrue(trackSourceKeys(emptyMap()).isEmpty())
        assertTrue(trackSourceHints(emptyMap(), null).isEmpty())
        assertEquals("deezer", normalizeSourceHintKey(" Deezer "))
        assertEquals("", normalizeSourceHintKey(" "))
        assertEquals("", normalizeSourceRemoteId("https://x/y"))
        assertEquals("", normalizeSourceRemoteId("a b"))
        assertEquals("", normalizeSourceRemoteId("bad\nvalue"))
        assertEquals("abc", normalizeSourceRemoteId(" abc "))
    }

    @Test
    fun matchExistingTrackIdUsesTheFirstMatchingProviderKey() {
        val keys = listOf(TrackSourceKey("deezer", "1"), TrackSourceKey("spotify", "sp1"))
        val seen = ArrayList<String>()
        val found =
            matchExistingTrackId(keys) { source, remote ->
                seen.add("$source=$remote")
                if (source == "spotify") "existing-track" else null
            }
        assertEquals("existing-track", found)
        assertEquals(listOf("deezer=1", "spotify=sp1"), seen)

        assertNull(matchExistingTrackId(keys) { _, _ -> null })
        assertNull(matchExistingTrackId(keys) { _, _ -> "   " })
        assertNull(matchExistingTrackId(emptyList()) { _, _ -> "never" })

        // A failing lookup must not abort matching the remaining providers.
        val recovered =
            matchExistingTrackId(keys) { source, _ ->
                if (source == "deezer") error("db busy") else "sp-track"
            }
        assertEquals("sp-track", recovered)

        assertEquals(
            "second",
            matchExistingTrackId(
                listOf(TrackSourceKey("a", "1"), TrackSourceKey("b", "2")),
            ) { source, _ -> if (source == "a") " " else " second " },
        )
    }

    @Test
    fun normalizePlaylistNameTrimsAndCapsLength() {
        assertEquals("Импорт", normalizePlaylistName("  Импорт  "))
        assertEquals("", normalizePlaylistName(null))
        assertEquals("", normalizePlaylistName("   "))
        assertEquals(300, normalizePlaylistName("x".repeat(400)).length)
    }

    @Test
    fun trackRecordFromNativeTrackNormalizesHintsAndKeepsFallbackId() {
        val record =
            trackRecordFromNativeTrack(
                NativeTrack(
                    id = "uuid-1",
                    title = "Song",
                    artists = listOf("Artist"),
                    album = null,
                    durationMs = 1000uL,
                    isrc = null,
                    isExplicit = false,
                    coverUrl = null,
                    localPath = null,
                    youtubeId = "vid1",
                    cueStartMs = null,
                    cueEndMs = null,
                    sourceHints = mapOf(" Deezer " to " 42 ", "spotify" to "https://bad"),
                ),
            )
        assertEquals("uuid-1", record.id)
        assertEquals(mapOf("deezer" to "42", "youtube" to "vid1"), record.sourceHints)

        val withoutId =
            trackRecordFromNativeTrack(
                NativeTrack(
                    id = " ",
                    title = "Song",
                    artists = listOf("Artist A", "Artist B"),
                    album = null,
                    durationMs = 0uL,
                    isrc = null,
                    isExplicit = false,
                    coverUrl = null,
                    localPath = null,
                    youtubeId = null,
                    cueStartMs = null,
                    cueEndMs = null,
                    sourceHints = emptyMap(),
                ),
            )
        assertEquals("Song|Artist A,Artist B", withoutId.id)
        assertTrue(withoutId.sourceHints.isEmpty())
    }

    // ---- Account secret keys ----------------------------------------------------------------

    @Test
    fun accountSecretKeysCoverSpotifyAndYoutube() {
        assertEquals("spotify.sp_dc", AccountSecretKeys.SPOTIFY_SP_DC)
        assertEquals("spotify.sp_key", AccountSecretKeys.SPOTIFY_SP_KEY)
        assertEquals("youtube.cookie", AccountSecretKeys.YOUTUBE_COOKIE)
        assertEquals(
            listOf("spotify.sp_dc", "spotify.sp_key", "youtube.cookie"),
            AccountSecretKeys.ALL,
        )
    }
}
