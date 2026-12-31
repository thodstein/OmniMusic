package dev.thodstein.omnimusic.native

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.util.TimeZone

class AlarmSchedulerTest {
    private val utc: TimeZone = TimeZone.getTimeZone("UTC")

    private fun ms(isoInstant: String): Long = Instant.parse(isoInstant).toEpochMilli()

    private fun trigger(
        nowIso: String,
        hour: Int,
        minute: Int,
        daysMask: Int,
        timeZone: TimeZone = utc,
    ): Long = AlarmScheduler.nextTriggerMs(ms(nowIso), hour, minute, daysMask, timeZone)

    @Test
    fun sameDayFutureFiresToday() {
        // 2026-01-05 is a Monday (bit 0).
        val trigger = trigger("2026-01-05T06:00:00Z", hour = 7, minute = 0, daysMask = 1)
        assertEquals("2026-01-05T07:00:00Z", Instant.ofEpochMilli(trigger).toString())
    }

    @Test
    fun sameDayFutureRespectsMinutesAndSeconds() {
        val beforeBoundary = trigger("2026-01-05T06:59:59Z", hour = 7, minute = 0, daysMask = 1)
        assertEquals("2026-01-05T07:00:00Z", Instant.ofEpochMilli(beforeBoundary).toString())
        val atBoundary = trigger("2026-01-05T07:00:00Z", hour = 7, minute = 0, daysMask = 1)
        assertEquals("2026-01-12T07:00:00Z", Instant.ofEpochMilli(atBoundary).toString())
        val afterBoundary = trigger("2026-01-05T07:00:30Z", hour = 7, minute = 0, daysMask = 1)
        assertEquals("2026-01-12T07:00:00Z", Instant.ofEpochMilli(afterBoundary).toString())
    }

    @Test
    fun passedTimeMovesToNextMatchingWeekday() {
        val nextWeek = trigger("2026-01-05T08:00:00Z", hour = 7, minute = 0, daysMask = 1)
        assertEquals("2026-01-12T07:00:00Z", Instant.ofEpochMilli(nextWeek).toString())

        // Sunday is bit 6: before and after today's time.
        val sundayFuture = trigger("2026-01-04T09:00:00Z", hour = 10, minute = 30, daysMask = 1 shl 6)
        assertEquals("2026-01-04T10:30:00Z", Instant.ofEpochMilli(sundayFuture).toString())
        val sundayPassed = trigger("2026-01-04T11:00:00Z", hour = 10, minute = 30, daysMask = 1 shl 6)
        assertEquals("2026-01-11T10:30:00Z", Instant.ofEpochMilli(sundayPassed).toString())
    }

    @Test
    fun multipleSelectedDaysPickTheNearestMatchingDay() {
        // Monday | Wednesday | Friday = bits 0, 2, 4.
        val mask = (1 shl 0) or (1 shl 2) or (1 shl 4)

        fun next(now: String): String =
            Instant.ofEpochMilli(trigger(now, hour = 7, minute = 0, daysMask = mask)).toString()

        // Monday after 07:00 -> Wednesday.
        assertEquals("2026-01-07T07:00:00Z", next("2026-01-05T09:00:00Z"))
        // Tuesday -> Wednesday.
        assertEquals("2026-01-07T07:00:00Z", next("2026-01-06T09:00:00Z"))
        // Wednesday before 07:00 -> same Wednesday.
        assertEquals("2026-01-07T07:00:00Z", next("2026-01-07T06:00:00Z"))
        // Friday after 07:00 -> Monday next week.
        assertEquals("2026-01-12T07:00:00Z", next("2026-01-09T09:00:00Z"))
        // Saturday -> Monday.
        assertEquals("2026-01-12T07:00:00Z", next("2026-01-10T12:00:00Z"))
    }

    @Test
    fun everyDayMaskFiresOnTheNextDayOnceTodayPassed() {
        val nextDay = trigger("2026-01-05T09:00:00Z", hour = 7, minute = 0, daysMask = 127)
        assertEquals("2026-01-06T07:00:00Z", Instant.ofEpochMilli(nextDay).toString())
        val today = trigger("2026-01-05T06:59:00Z", hour = 7, minute = 0, daysMask = 127)
        assertEquals("2026-01-05T07:00:00Z", Instant.ofEpochMilli(today).toString())
    }

    @Test
    fun weekdayMappingCrossesSundayToMonday() {
        // Sunday 23:30 UTC with a Monday-only alarm -> Monday morning.
        val mondayMorning = trigger("2026-01-04T23:30:00Z", hour = 7, minute = 15, daysMask = 1)
        assertEquals("2026-01-05T07:15:00Z", Instant.ofEpochMilli(mondayMorning).toString())
    }

    @Test
    fun dayMaskIsEvaluatedInTheRequestedTimeZone() {
        val newYork = TimeZone.getTimeZone("America/New_York")
        // 2026-01-05T02:00:00Z is still Sunday 21:00 in New York (EST, UTC-5).
        val trigger = trigger("2026-01-05T02:00:00Z", hour = 22, minute = 0, daysMask = 1 shl 6, timeZone = newYork)
        // Sunday 22:00 EST -> 2026-01-05T03:00:00Z (Monday in UTC, still the same Sunday in New York).
        assertEquals("2026-01-05T03:00:00Z", Instant.ofEpochMilli(trigger).toString())
    }

    @Test
    fun dstSpringForwardKeepsLocalWallClockTime() {
        val newYork = TimeZone.getTimeZone("America/New_York")
        // 2026-03-08 is the US spring-forward day (02:00 EST -> 03:00 EDT).
        val nextMorning =
            trigger("2026-03-07T12:00:00Z", hour = 7, minute = 0, daysMask = 127, timeZone = newYork)
        // 07:00 EDT is 11:00 UTC (one hour earlier than the previous 07:00 EST day).
        assertEquals("2026-03-08T11:00:00Z", Instant.ofEpochMilli(nextMorning).toString())

        // A wall time inside the DST gap shifts forward to the first valid instant (03:30 EDT).
        val gap =
            trigger("2026-03-07T12:00:00Z", hour = 2, minute = 30, daysMask = 127, timeZone = newYork)
        assertEquals("2026-03-08T07:30:00Z", Instant.ofEpochMilli(gap).toString())
    }

    @Test
    fun dstFallBackKeepsLocalWallClockTime() {
        val newYork = TimeZone.getTimeZone("America/New_York")
        // 2026-11-01 is the US fall-back day; 07:00 local is EST (UTC-5) -> 12:00 UTC.
        val nextMorning =
            trigger("2026-10-31T12:00:00Z", hour = 7, minute = 0, daysMask = 127, timeZone = newYork)
        assertEquals("2026-11-01T12:00:00Z", Instant.ofEpochMilli(nextMorning).toString())
    }

    @Test
    fun invalidInputsAreRejected() {
        assertThrows(IllegalArgumentException::class.java) {
            AlarmScheduler.nextTriggerMs(
                ms("2026-01-05T06:00:00Z"),
                hour = 24,
                minute = 0,
                daysMask = 1,
                timeZone = utc,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            AlarmScheduler.nextTriggerMs(
                ms("2026-01-05T06:00:00Z"),
                hour = -1,
                minute = 0,
                daysMask = 1,
                timeZone = utc,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            AlarmScheduler.nextTriggerMs(
                ms("2026-01-05T06:00:00Z"),
                hour = 7,
                minute = 60,
                daysMask = 1,
                timeZone = utc,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            AlarmScheduler.nextTriggerMs(
                ms("2026-01-05T06:00:00Z"),
                hour = 7,
                minute = -5,
                daysMask = 1,
                timeZone = utc,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            AlarmScheduler.nextTriggerMs(ms("2026-01-05T06:00:00Z"), hour = 7, minute = 0, daysMask = 0, timeZone = utc)
        }
        // No valid weekday bits (only an out-of-contract bit 7).
        assertThrows(IllegalArgumentException::class.java) {
            AlarmScheduler.nextTriggerMs(
                ms("2026-01-05T06:00:00Z"),
                hour = 7,
                minute = 0,
                daysMask = 0x80,
                timeZone = utc,
            )
        }
    }

    @Test
    fun validationHelpersMatchContract() {
        assertTrue(AlarmScheduler.isValidHour(0))
        assertTrue(AlarmScheduler.isValidHour(23))
        assertFalse(AlarmScheduler.isValidHour(-1))
        assertFalse(AlarmScheduler.isValidHour(24))
        assertTrue(AlarmScheduler.isValidMinute(0))
        assertTrue(AlarmScheduler.isValidMinute(59))
        assertFalse(AlarmScheduler.isValidMinute(60))
        assertTrue(AlarmScheduler.isValidDaysMask(1))
        assertTrue(AlarmScheduler.isValidDaysMask(127))
        assertFalse(AlarmScheduler.isValidDaysMask(0))
        assertFalse(AlarmScheduler.isValidDaysMask(0x80))
        // Bits outside the 7-day contract are ignored as long as one valid day is selected.
        assertTrue(AlarmScheduler.isValidDaysMask(0x80 or (1 shl 4)))
    }

    @Test
    fun pendingIntentRequestCodeIsStableAndPositive() {
        val code = AlarmScheduler.requestCodeFor("alarm-uuid-1")
        assertTrue(code >= 0)
        assertEquals(code, AlarmScheduler.requestCodeFor("alarm-uuid-1"))
        assertNotEquals(code, AlarmScheduler.requestCodeFor("alarm-uuid-2"))
        // Fixed ids keep the same code across calls/processes (String.hashCode is specified).
        assertEquals("alarm-1".hashCode() and Int.MAX_VALUE, AlarmScheduler.requestCodeFor("alarm-1"))
    }
}
