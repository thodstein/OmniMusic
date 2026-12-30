package dev.thodstein.omnimusic.native

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PlaybackRoutingTest {
    @Test
    fun stoppedVpnRoutesDirectWithoutProxy() {
        val route =
            PlaybackRouteResolver.resolve(
                vpnState = "stopped",
                vpnRequestedMode = "auto",
                proxyHost = "127.0.0.1",
                proxyPort = 0,
            )
        assertEquals(PlaybackRouteResolver.VPN_MODE_DIRECT_ONLY, route.mode)
        assertEquals(null, route.socksPort)
        assertNull(route.httpProxy)
        assertFalse(route.proxyRunning)
        assertFalse(route.requiresVpnProxy)
    }

    @Test
    fun runningVpnRoutesThroughLoopbackProxy() {
        val route =
            PlaybackRouteResolver.resolve(
                vpnState = "running",
                vpnRequestedMode = "auto",
                proxyHost = "127.0.0.1",
                proxyPort = 10808,
            )
        assertEquals(PlaybackRouteResolver.VPN_MODE_AUTO, route.mode)
        assertEquals(10808.toUShort(), route.socksPort)
        assertEquals(PlaybackProxy("127.0.0.1", 10808), route.httpProxy)
        assertTrue(route.proxyRunning)
        assertFalse(route.requiresVpnProxy)

        // Non-loopback hosts are never used: the sidecar is loopback-only.
        val nonLoopback =
            PlaybackRouteResolver.resolve(
                vpnState = "running",
                vpnRequestedMode = "auto",
                proxyHost = "10.0.0.5",
                proxyPort = 2080,
            )
        assertEquals("127.0.0.1", nonLoopback.httpProxy?.host)
        assertEquals(2080, nonLoopback.httpProxy?.port)
    }

    @Test
    fun vpnOnlySelectionMapsModeAndRequiresRunningProxy() {
        val running =
            PlaybackRouteResolver.resolve(
                vpnState = "running",
                vpnRequestedMode = "auto",
                proxyHost = "127.0.0.1",
                proxyPort = 10808,
                vpnOnlySelected = true,
            )
        assertEquals(PlaybackRouteResolver.VPN_MODE_VPN_ONLY, running.mode)
        assertEquals(10808.toUShort(), running.socksPort)
        assertNotNull(running.httpProxy)
        assertFalse(running.requiresVpnProxy)

        val fromStatusMode =
            PlaybackRouteResolver.resolve(
                vpnState = "running",
                vpnRequestedMode = "vpn_only",
                proxyHost = "127.0.0.1",
                proxyPort = 10809,
            )
        assertEquals(PlaybackRouteResolver.VPN_MODE_VPN_ONLY, fromStatusMode.mode)
        assertEquals(10809.toUShort(), fromStatusMode.socksPort)

        val unavailable =
            PlaybackRouteResolver.resolve(
                vpnState = "stopped",
                vpnRequestedMode = "auto",
                proxyHost = "127.0.0.1",
                proxyPort = 0,
                vpnOnlySelected = true,
            )
        assertEquals(PlaybackRouteResolver.VPN_MODE_VPN_ONLY, unavailable.mode)
        assertNull(unavailable.socksPort)
        assertNull(unavailable.httpProxy)
        assertTrue(unavailable.requiresVpnProxy)
    }

    @Test
    fun playlistUrlsAreDetectedIgnoringCaseAndQuery() {
        assertTrue(PlaybackRequestBuilder.isPlaylistUrl("https://radio.example/stream.m3u8"))
        assertTrue(PlaybackRequestBuilder.isPlaylistUrl("http://radio.example/list.PLS?token=abc"))
        assertTrue(PlaybackRequestBuilder.isPlaylistUrl("https://radio.example/stream.m3u#frag"))
        assertTrue(PlaybackRequestBuilder.isPlaylistUrl("https://radio.example/play?format=m3u8"))
        assertTrue(PlaybackRequestBuilder.isPlaylistUrl("https://radio.example/api/stream?playlist=1"))
        assertFalse(PlaybackRequestBuilder.isPlaylistUrl("https://radio.example/stream.mp3"))
        assertFalse(PlaybackRequestBuilder.isPlaylistUrl("https://radio.example/aac?token=1"))
        assertFalse(PlaybackRequestBuilder.isPlaylistUrl(""))
        assertFalse(PlaybackRequestBuilder.isPlaylistUrl(null))
    }

    @Test
    fun expiryDecisionHandlesMissingExpiryAndSafetyMargin() {
        assertFalse(PlaybackRequestBuilder.isExpired(null, nowMs = 1_000_000L))
        assertFalse(PlaybackRequestBuilder.isExpired(2_000_000L, nowMs = 1_000_000L))
        // Default safety margin is one minute.
        assertFalse(PlaybackRequestBuilder.isExpired(1_061_000L, nowMs = 1_000_000L))
        assertTrue(PlaybackRequestBuilder.isExpired(1_060_000L, nowMs = 1_000_000L))
        assertTrue(PlaybackRequestBuilder.isExpired(1_000_000L, nowMs = 1_000_000L, safetyMarginMs = 0L))
        assertFalse(PlaybackRequestBuilder.isExpired(1_000_001L, nowMs = 1_000_000L, safetyMarginMs = 0L))
    }

    @Test
    fun mergeHeadersAppliesItemHeadersAndDefaultUserAgentFallback() {
        val merged =
            PlaybackRequestBuilder.mergeHeaders(
                itemHeaders = mapOf("User-Agent" to "InnerTube/1.0", "X-Goog-Key" to "k"),
                existingHeaders = mapOf("User-Agent" to "old", "Accept" to "*/*"),
                defaultUserAgent = "OmniMusic/0.1",
            )
        assertEquals("InnerTube/1.0", merged["User-Agent"])
        assertEquals("k", merged["X-Goog-Key"])
        assertEquals("*/*", merged["Accept"])
        assertEquals(1, merged.keys.count { it.equals("User-Agent", ignoreCase = true) })

        val withDefault =
            PlaybackRequestBuilder.mergeHeaders(
                itemHeaders = mapOf("X-Token" to "abc"),
                existingHeaders = emptyMap(),
                defaultUserAgent = "OmniMusic/0.1",
            )
        assertEquals("OmniMusic/0.1", withDefault["User-Agent"])
        assertEquals("abc", withDefault["X-Token"])

        val caseInsensitiveUa =
            PlaybackRequestBuilder.mergeHeaders(
                itemHeaders = mapOf("user-agent" to "Custom/2"),
                existingHeaders = mapOf("User-Agent" to "old"),
                defaultUserAgent = "OmniMusic/0.1",
            )
        assertEquals("Custom/2", caseInsensitiveUa["user-agent"])
        assertFalse(caseInsensitiveUa.containsKey("User-Agent"))
        assertEquals(1, caseInsensitiveUa.keys.count { it.equals("User-Agent", ignoreCase = true) })

        val blankHeaders =
            PlaybackRequestBuilder.mergeHeaders(
                itemHeaders = mapOf("X-Empty" to " "),
                defaultUserAgent = "OmniMusic/0.1",
            )
        assertEquals(mapOf("User-Agent" to "OmniMusic/0.1"), blankHeaders)
    }

    @Test
    fun streamHeaderRegistryIsBoundedAndEvictsOldest() {
        val registry = StreamHeaderRegistry(maxEntries = 3)
        assertTrue(registry.remember("https://a/1", mapOf("User-Agent" to "UA1")))
        assertTrue(registry.remember("https://a/2", mapOf("User-Agent" to "UA2")))
        assertTrue(registry.remember("https://a/3", mapOf("User-Agent" to "UA3")))
        assertEquals(3, registry.size())
        assertEquals("UA2", registry.headersFor("https://a/2")["User-Agent"])

        assertTrue(registry.remember("https://a/4", mapOf("User-Agent" to "UA4")))
        assertEquals(3, registry.size())
        assertTrue(registry.headersFor("https://a/1").isEmpty())
        assertEquals("UA2", registry.headersFor("https://a/2")["User-Agent"])

        assertFalse(registry.remember("https://a/5", emptyMap()))
        registry.clear()
        assertEquals(0, registry.size())
        assertTrue(registry.headersFor("https://a/4").isEmpty())
    }

    @Test
    fun publicKeysProvideBuiltInDefaultsAndOnlyStoreOverrides() {
        assertEquals("b78b45822bf96da886e41623cd85a280", PublicKeys.effectiveLastfmKey(null))
        assertEquals("b78b45822bf96da886e41623cd85a280", PublicKeys.effectiveLastfmKey("  "))
        assertEquals("custom", PublicKeys.effectiveLastfmKey(" custom "))
        assertEquals("2194dc94997f0d60e65266c8fb832095", PublicKeys.effectiveLastfmSecret(""))
        assertEquals("ytsV9dEEIa", PublicKeys.effectiveAcoustidKey(""))
        assertEquals("custom", PublicKeys.effectiveAcoustidKey("custom"))
        assertNull(PublicKeys.storedOverride(PublicKeys.ACOUSTID_APPLICATION_KEY, PublicKeys.ACOUSTID_APPLICATION_KEY))
        assertNull(PublicKeys.storedOverride("", PublicKeys.ACOUSTID_APPLICATION_KEY))
        assertEquals("user-key", PublicKeys.storedOverride(" user-key ", PublicKeys.ACOUSTID_APPLICATION_KEY))
    }
}
