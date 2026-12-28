package dev.thodstein.omnimusic.native

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CatalogAndMediaIdTest {
    @Test
    fun radioCatalogParsesFallbackSchema() {
        val json =
            """
            {
              "schema_version": 1,
              "stations": [
                {
                  "id": "ru-test",
                  "name": "Тест FM",
                  "stream_url": "https://example.invalid/stream",
                  "homepage": "https://example.invalid",
                  "favicon_url": "https://example.invalid/fav.ico",
                  "country_code": "RU",
                  "tags": ["dance", "russia"],
                  "codec": "AAC",
                  "bitrate_kbps": 96,
                  "region_route": "DirectRF",
                  "is_custom": false
                },
                {"id": "", "name": "broken", "stream_url": "https://example.invalid/x"},
                {
                  "id": "eu-test",
                  "name": "EU",
                  "stream_url": "https://example.invalid/eu",
                  "country_code": "DE",
                  "codec": "MP3",
                  "bitrate_kbps": 128,
                  "tags": []
                }
              ]
            }
            """.trimIndent()

        val stations = RadioCatalog.parse(json)
        assertEquals(2, stations.size)

        val first = stations[0]
        assertEquals("ru-test", first.id)
        assertEquals("Тест FM", first.name)
        assertEquals("https://example.invalid/stream", first.streamUrl)
        assertEquals("https://example.invalid", first.homepage)
        assertEquals("RU", first.countryCode)
        assertEquals("AAC", first.codec)
        assertEquals(96, first.bitrateKbps)
        assertEquals(listOf("dance", "russia"), first.tags)
        assertEquals("DirectRF", first.regionRoute)
        assertFalse(first.isCustom)

        val second = stations[1]
        assertEquals("eu-test", second.id)
        assertEquals("Auto", second.regionRoute)
        assertEquals(128, second.bitrateKbps)
        assertNull(second.homepage)
    }

    @Test
    fun radioCatalogHandlesMissingStationsArray() {
        assertEquals(0, RadioCatalog.parse("{}").size)
    }

    @Test
    fun coverProviderRejectsTraversalAndUnsafeIds() {
        assertTrue(CoverArtProvider.isSafeCoverId("abc123"))
        assertTrue(CoverArtProvider.isSafeCoverId("track-1_sha256.abc"))
        assertFalse(CoverArtProvider.isSafeCoverId("../secret"))
        assertFalse(CoverArtProvider.isSafeCoverId("a/b"))
        assertFalse(CoverArtProvider.isSafeCoverId("a..b"))
        assertFalse(CoverArtProvider.isSafeCoverId(""))
        assertFalse(CoverArtProvider.isSafeCoverId(".hidden"))
        assertFalse(CoverArtProvider.isSafeCoverId("a\\b"))
    }

    @Test
    fun mediaIdsRoundTrip() {
        assertEquals("local:trk-1", MediaIds.localTrack("trk-1"))
        assertEquals("trk-1", MediaIds.localTrackId("local:trk-1"))
        assertNull(MediaIds.localTrackId("ytm:dQw4w9WgXcQ"))
        assertEquals("ytm:dQw4w9WgXcQ", MediaIds.ytmTrack("dQw4w9WgXcQ"))
        assertEquals("dQw4w9WgXcQ", MediaIds.ytmVideoId("ytm:dQw4w9WgXcQ"))
        assertEquals("radio:ru-record-main", MediaIds.radioStation("ru-record-main"))
        assertEquals("ru-record-main", MediaIds.radioStationId("radio:ru-record-main"))
        assertNull(MediaIds.radioStationId("library:favorites"))
    }

    @Test
    fun durationFormattingClampsAndFormats() {
        assertEquals("--:--", formatDurationMs(0L))
        assertEquals("--:--", formatDurationMs(-5L))
        assertEquals("0:05", formatDurationMs(5_000L))
        assertEquals("2:05", formatDurationMs(125_000L))
        assertEquals("1:02:03", formatDurationMs(3_723_000L))
    }
}
