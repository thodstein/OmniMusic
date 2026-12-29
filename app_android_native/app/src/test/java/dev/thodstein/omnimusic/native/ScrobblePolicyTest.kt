package dev.thodstein.omnimusic.native

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ScrobblePolicyTest {
    @Test
    fun shortTracksAreNeverScrobbled() {
        assertFalse(ScrobblePolicy.isEligible(playedMs = 30_000, durationMs = 30_000, completed = true))
        assertFalse(ScrobblePolicy.isEligible(playedMs = 29_000, durationMs = 29_000, completed = true))
    }

    @Test
    fun halfDurationOrCompletionIsRequiredForKnownLength() {
        assertFalse(ScrobblePolicy.isEligible(playedMs = 149_999, durationMs = 300_000))
        assertTrue(ScrobblePolicy.isEligible(playedMs = 150_000, durationMs = 300_000))
        assertTrue(ScrobblePolicy.isEligible(playedMs = 5_000, durationMs = 300_000, completed = true))
        assertFalse(ScrobblePolicy.isEligible(playedMs = 10_000, durationMs = 60_000, completed = false))
    }

    @Test
    fun unknownLengthRequiresFourMinutesOrCompletion() {
        assertFalse(ScrobblePolicy.isEligible(playedMs = 239_999, durationMs = 0))
        assertTrue(ScrobblePolicy.isEligible(playedMs = 240_000, durationMs = 0))
        assertTrue(ScrobblePolicy.isEligible(playedMs = 1_000, durationMs = 0, completed = true))
    }

    @Test
    fun radioAndPodcastsAreExcludedFromScrobbling() {
        assertTrue(ScrobblePolicy.isScrobbleableMediaId("ytm:dQw4w9WgXcQ"))
        assertTrue(ScrobblePolicy.isScrobbleableMediaId("local:track-1"))
        assertFalse(ScrobblePolicy.isScrobbleableMediaId("radio:station-1"))
        assertFalse(ScrobblePolicy.isScrobbleableMediaId("podcast:episode-1"))
    }

    @Test
    fun retryBackoffIsBounded() {
        assertEquals(60_000L, ScrobblePolicy.retryDelayMs(0))
        assertEquals(120_000L, ScrobblePolicy.retryDelayMs(1))
        assertEquals(1_800_000L, ScrobblePolicy.retryDelayMs(10))
        assertEquals(60_000L, ScrobblePolicy.retryDelayMs(-3))
    }
}
