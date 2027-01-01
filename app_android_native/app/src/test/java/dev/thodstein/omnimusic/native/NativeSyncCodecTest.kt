package dev.thodstein.omnimusic.native

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NativeSyncCodecTest {
    @Test
    fun tlsModeNormalizationAndPinRequirement() {
        assertEquals(SyncTlsMode.SYSTEM, SyncTlsMode.normalize(null))
        assertEquals(SyncTlsMode.SYSTEM, SyncTlsMode.normalize("  "))
        assertEquals(SyncTlsMode.SYSTEM, SyncTlsMode.normalize("system"))
        assertEquals(SyncTlsMode.SYSTEM, SyncTlsMode.normalize("bogus"))
        assertEquals(SyncTlsMode.PINNED, SyncTlsMode.normalize(" Pinned "))
        assertEquals(SyncTlsMode.SELF_SIGNED, SyncTlsMode.normalize("self-signed"))
        assertEquals(SyncTlsMode.SELF_SIGNED, SyncTlsMode.normalize("SELF_SIGNED"))
        assertEquals(listOf("system", "pinned", "self_signed"), SyncTlsMode.ALL)

        assertFalse(SyncTlsMode.requiresPin(SyncTlsMode.SYSTEM))
        assertTrue(SyncTlsMode.requiresPin(SyncTlsMode.PINNED))
        assertTrue(SyncTlsMode.requiresPin(SyncTlsMode.SELF_SIGNED))
        assertEquals("System", SyncTlsMode.label("system"))
        assertEquals("Pinned", SyncTlsMode.label("pinned"))
        assertEquals("Self-signed", SyncTlsMode.label("SELF-SIGNED"))
    }

    @Test
    fun tlsProbeParsingHandlesNonePeerAndInvalidPayloads() {
        assertEquals(TlsProbeOutcome.NotApplicable, parseTlsProbe("none"))
        assertEquals(TlsProbeOutcome.NotApplicable, parseTlsProbe("  "))

        val peerJson =
            """
            {
              "spki_sha256_hex": "${"ab".repeat(32)}",
              "subject": "CN=omnimusic-lan",
              "issuer": "CN=omnimusic-lan",
              "not_before_ms": 1700000000000,
              "not_after_ms": 1700604800000
            }
            """.trimIndent()
        val peer = parseTlsProbe(peerJson)
        assertTrue(peer is TlsProbeOutcome.Peer)
        val info = (peer as TlsProbeOutcome.Peer).info
        assertEquals("ab".repeat(32), info.spkiSha256Hex)
        assertEquals("CN=omnimusic-lan", info.subject)
        assertEquals(1700000000000L, info.notBeforeMs)
        assertEquals(1700604800000L, info.notAfterMs)

        assertTrue(parseTlsProbe("not json") is TlsProbeOutcome.Invalid)
        assertTrue(parseTlsProbe("{\"subject\":\"x\"}") is TlsProbeOutcome.Invalid)
    }

    @Test
    fun tlsTimestampFormattingIsUtcAndHandlesUnset() {
        assertEquals("—", formatTlsTimestamp(0L))
        assertEquals("—", formatTlsTimestamp(-5L))
        assertEquals("2023-11-14 22:13Z", formatTlsTimestamp(1_700_000_000_000L))
    }

    @Test
    fun lanPlaybackStateJsonCarriesRequiredCanonicalTrackFieldsAndRoundTrips() {
        val json =
            buildLanPlaybackStateJson(
                title = "Song",
                artist = "Artist A, Artist B",
                isPlaying = true,
                positionMs = 42_000L,
                hostName = "Pixel",
                updatedAtMs = 1_790_000_000_000L,
            )
        val obj = JSONObject(json)
        assertEquals(true, obj.getBoolean("is_playing"))
        assertEquals(42_000L, obj.getLong("position_ms"))
        assertEquals("Pixel", obj.getString("host_name"))
        assertEquals(1_790_000_000_000L, obj.getLong("updated_at_ms"))
        assertFalse(obj.getBoolean("jam_mode"))
        assertEquals(0, obj.getJSONArray("queue").length())
        val track = obj.getJSONObject("track")
        assertEquals("Song", track.getString("title"))
        val artists = track.getJSONArray("artists")
        assertEquals(2, artists.length())
        assertEquals("Artist A", artists.getString(0))
        assertEquals("Artist B", artists.getString(1))
        assertEquals("none", track.getString("cache_status"))
        assertFalse(track.getBoolean("is_explicit"))
        assertFalse(track.getBoolean("has_clean_version"))
        assertEquals(1_790_000_000_000L, track.getLong("added_at_ms"))
        assertEquals(0, track.getJSONObject("source_hints").length())
        assertEquals(track.getString("id"), obj.getString("track_id"))

        val summary = parseLanPlaybackState(json)
        assertNotNull(summary)
        assertEquals("Pixel", summary!!.hostName)
        assertEquals("Song", summary.trackTitle)
        assertEquals("Artist A, Artist B", summary.artist)
        assertTrue(summary.isPlaying)
        assertEquals(42_000L, summary.positionMs)
        assertEquals(1_790_000_000_000L, summary.updatedAtMs)
        assertFalse(summary.jamMode)
        assertEquals(0, summary.queueSize)
    }

    @Test
    fun lanPlaybackStateWithoutTrackIsIdleAndInvalidPayloadIsRejected() {
        val idle =
            buildLanPlaybackStateJson(
                title = null,
                artist = null,
                isPlaying = false,
                positionMs = -100L,
                hostName = " ",
                updatedAtMs = 5L,
                jamMode = true,
            )
        val obj = JSONObject(idle)
        assertTrue(obj.isNull("track"))
        assertTrue(obj.isNull("track_id"))
        assertEquals(0L, obj.getLong("position_ms"))
        assertEquals("OmniMusic Android", obj.getString("host_name"))
        assertTrue(obj.getBoolean("jam_mode"))

        val summary = parseLanPlaybackState(idle)
        assertNotNull(summary)
        assertNull(summary!!.trackTitle)
        assertNull(summary.artist)
        assertFalse(summary.isPlaying)
        assertTrue(summary.jamMode)

        assertNull(parseLanPlaybackState("{}"))
        assertNull(parseLanPlaybackState("not json"))
    }

    @Test
    fun lanServerStartAndPingParsing() {
        val pairing = "{\"peerId\":\"omnimusic-a\",\"lanToken\":\"${"0f".repeat(32)}\"}"
        val startedJson =
            JSONObject()
                .put("addr", "192.168.1.10:8765")
                .put("pairing", pairing)
                .toString()
        val started = parseLanServerStart(startedJson)
        assertNotNull(started)
        assertEquals("192.168.1.10:8765", started!!.addr)
        assertEquals(pairing, started.pairing)
        assertNull(parseLanServerStart("{\"addr\":\"\"}"))
        assertNull(parseLanServerStart("nope"))

        val ping = parseLanPing("{\"rtt_ms\":12,\"offset_ms\":-7,\"server_time_ms\":1790000000000}")
        assertNotNull(ping)
        assertEquals(12L, ping!!.rttMs)
        assertEquals(-7L, ping.offsetMs)
        assertEquals(1_790_000_000_000L, ping.serverTimeMs)
        assertNull(parseLanPing("{}"))
    }

    @Test
    fun stripLanCertFingerprintKeepsPeerAndToken() {
        val withPin =
            "{\"peerId\":\"omnimusic-a\",\"lanToken\":\"${"0f".repeat(
                32,
            )}\",\"certFingerprint\":\"${"ab".repeat(32)}\"}"
        val stripped = stripLanCertFingerprint(withPin)
        assertNotNull(stripped)
        val obj = JSONObject(stripped!!)
        assertEquals("omnimusic-a", obj.getString("peerId"))
        assertEquals("0f".repeat(32), obj.getString("lanToken"))
        assertFalse(obj.has("certFingerprint"))
        // Stripping an already plain pairing is idempotent.
        assertEquals(stripped, stripLanCertFingerprint(stripped))
        assertNull(stripLanCertFingerprint("{\"peerId\":\"only\"}"))
        assertNull(stripLanCertFingerprint("not json"))
    }

    @Test
    fun lanServerPairingForStartStripsFingerprintOnlyForPlainServers() {
        val withPin =
            "{\"peerId\":\"omnimusic-a\",\"lanToken\":\"${"0f".repeat(
                32,
            )}\",\"certFingerprint\":\"${"ab".repeat(32)}\"}"
        assertNull(lanServerPairingForStart(null, false))
        assertNull(lanServerPairingForStart(null, true))

        val plainStart = lanServerPairingForStart(withPin, false)
        assertNotNull(plainStart)
        val plainObj = JSONObject(plainStart!!)
        assertFalse(plainObj.has("certFingerprint"))
        assertEquals("omnimusic-a", plainObj.getString("peerId"))
        assertEquals("0f".repeat(32), plainObj.getString("lanToken"))
        assertNull(lanServerPairingForStart("not json", false))

        // TLS restarts reuse the stored pairing as-is; Rust stamps the fresh fingerprint.
        assertEquals(withPin, lanServerPairingForStart(withPin, true))
        val plainPairing = "{\"peerId\":\"omnimusic-b\",\"lanToken\":\"${"1a".repeat(32)}\"}"
        assertEquals(plainPairing, lanServerPairingForStart(plainPairing, false))
    }

    @Test
    fun lanServerStartResponseKeepsCanonicalServerPairingWithTlsFingerprint() {
        val generated = "{\"peerId\":\"omnimusic-srv\",\"lanToken\":\"${"0f".repeat(32)}\"}"
        val canonical =
            JSONObject(generated)
                .put("certFingerprint", "ab".repeat(32))
                .toString()
        val response =
            JSONObject()
                .put("addr", "192.168.1.42:8765")
                .put("pairing", canonical)
                .toString()
        val started = parseLanServerStart(response)
        assertNotNull(started)
        assertEquals("192.168.1.42:8765", started!!.addr)
        // The persisted pairing must be the server-returned canonical JSON, not the pre-generated one.
        assertEquals(canonical, started.pairing)
        assertEquals("ab".repeat(32), JSONObject(started.pairing).getString("certFingerprint"))
    }

    @Test
    fun lanSummaryFormatting() {
        assertEquals("0:00", formatPlaybackPosition(0L))
        assertEquals("0:59", formatPlaybackPosition(59_999L))
        assertEquals("2:05", formatPlaybackPosition(125_000L))
        val summary =
            LanPlaybackSummary(
                hostName = "Desktop",
                trackTitle = "Track",
                artist = "Artist",
                isPlaying = true,
                positionMs = 65_000L,
                updatedAtMs = 1L,
                jamMode = true,
                queueSize = 2,
            )
        assertEquals("▶ Track — Artist · 1:05 · Desktop · Jam", describeLanPlayback(summary))
        val idle =
            LanPlaybackSummary(
                hostName = "",
                trackTitle = null,
                artist = null,
                isPlaying = false,
                positionMs = 0L,
                updatedAtMs = 1L,
                jamMode = false,
                queueSize = 0,
            )
        assertEquals("⏸ — · 0:00 · ?", describeLanPlayback(idle))
    }
}
