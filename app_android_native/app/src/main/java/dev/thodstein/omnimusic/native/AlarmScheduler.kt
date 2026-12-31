package dev.thodstein.omnimusic.native

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import java.time.Instant
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZonedDateTime
import java.util.TimeZone

/**
 * Schedules real [AlarmManager] alarms for the native client.
 *
 * - Weekdays use the shared 7-bit mask contract: bit 0 = Monday ... bit 6 = Sunday, identical to
 *   `alarms.days_mask` and the Compose alarm editor.
 * - [nextTriggerMs] is pure and DST-safe: candidates are built with [ZonedDateTime] in the target
 *   [TimeZone], so a 07:00 alarm keeps 07:00 local wall-clock time across DST transitions (a
 *   non-existent wall time inside a DST gap shifts forward to the first valid instant).
 * - Exact alarms are used when allowed (API < 31 or [AlarmManager.canScheduleExactAlarms]);
 *   otherwise the scheduler falls back to inexact `setAndAllowWhileIdle` so the alarm still fires.
 */
internal object AlarmScheduler {
    const val ACTION_ALARM = "dev.thodstein.omnimusic.native.action.ALARM"
    const val EXTRA_ALARM_ID = "dev.thodstein.omnimusic.native.extra.ALARM_ID"
    const val EXTRA_ALARM_LABEL = "dev.thodstein.omnimusic.native.extra.ALARM_LABEL"
    const val EXTRA_SOURCE_TYPE = "dev.thodstein.omnimusic.native.extra.ALARM_SOURCE_TYPE"
    const val EXTRA_SOURCE_REF = "dev.thodstein.omnimusic.native.extra.ALARM_SOURCE_REF"
    const val EXTRA_FADE_SECONDS = "dev.thodstein.omnimusic.native.extra.ALARM_FADE_SECONDS"

    private const val WEEK_DAYS = 7
    private const val ALL_DAYS_MASK = 0x7F

    fun isValidHour(hour: Int): Boolean = hour in 0..23

    fun isValidMinute(minute: Int): Boolean = minute in 0..59

    fun isValidDaysMask(daysMask: Int): Boolean = daysMask and ALL_DAYS_MASK != 0

    /**
     * Returns the next trigger instant strictly after [nowMs] for [hour]:[minute] on one of the
     * weekdays selected by [daysMask] (bit 0 = Monday ... bit 6 = Sunday).
     *
     * If today is not selected or today's time has already passed (or equals [nowMs]), the next
     * matching weekday is chosen — at most seven days ahead.
     *
     * @throws IllegalArgumentException when hour/minute are out of range or no weekday is selected.
     */
    fun nextTriggerMs(
        nowMs: Long,
        hour: Int,
        minute: Int,
        daysMask: Int,
        timeZone: TimeZone = TimeZone.getDefault(),
    ): Long {
        require(isValidHour(hour)) { "hour must be in 0..23: $hour" }
        require(isValidMinute(minute)) { "minute must be in 0..59: $minute" }
        require(isValidDaysMask(daysMask)) { "daysMask must select at least one weekday: $daysMask" }
        val zone: ZoneId = timeZone.toZoneId()
        val now = ZonedDateTime.ofInstant(Instant.ofEpochMilli(nowMs), zone)
        val today = now.toLocalDate()
        val time = LocalTime.of(hour, minute)
        for (offset in 0..WEEK_DAYS) {
            val date = today.plusDays(offset.toLong())
            val dayIndex = date.dayOfWeek.value - 1 // Monday = 0 ... Sunday = 6
            if (daysMask and (1 shl dayIndex) == 0) continue
            val candidate = ZonedDateTime.of(date, time, zone).toInstant().toEpochMilli()
            if (candidate > nowMs) return candidate
        }
        error("No matching weekday within a week for daysMask=$daysMask")
    }

    /** Stable positive PendingIntent request code derived from the alarm id. */
    fun requestCodeFor(alarmId: String): Int = alarmId.hashCode() and Int.MAX_VALUE

    /** True when exact alarms may be scheduled on this device (always true below API 31). */
    fun canScheduleExactAlarms(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        val manager = context.applicationContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
        return manager?.canScheduleExactAlarms() == true
    }

    /**
     * Schedules (or replaces) the next occurrence of [alarm]. Disabled alarms are cancelled.
     *
     * @return true when the alarm was handed to [AlarmManager].
     */
    fun schedule(
        context: Context,
        alarm: AlarmRecord,
    ): Boolean {
        val appContext = context.applicationContext
        if (!alarm.enabled ||
            !isValidHour(alarm.hour) ||
            !isValidMinute(alarm.minute) ||
            !isValidDaysMask(alarm.daysMask)
        ) {
            cancel(appContext, alarm.id)
            return false
        }
        val manager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return false
        val triggerAtMs =
            runCatching {
                nextTriggerMs(System.currentTimeMillis(), alarm.hour, alarm.minute, alarm.daysMask)
            }.getOrNull() ?: return false
        val pending = alarmPendingIntent(appContext, alarm, PendingIntent.FLAG_UPDATE_CURRENT)
        return try {
            scheduleAt(manager, triggerAtMs, pending)
            true
        } catch (_: SecurityException) {
            // Exact-alarm access can be revoked between the check and the call: fall back to inexact.
            runCatching { scheduleInexact(manager, triggerAtMs, pending) }.isSuccess
        } catch (_: RuntimeException) {
            false
        }
    }

    /** Cancels the scheduled alarm with [alarmId]; safe to call when nothing is scheduled. */
    fun cancel(
        context: Context,
        alarmId: String,
    ) {
        if (alarmId.isBlank()) return
        val appContext = context.applicationContext
        val manager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
        val intent = baseIntent(appContext, alarmId)
        val pending =
            PendingIntent.getBroadcast(
                appContext,
                requestCodeFor(alarmId),
                intent,
                PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE,
            ) ?: return
        runCatching {
            manager.cancel(pending)
            pending.cancel()
        }
    }

    /** Re-arms all enabled alarms (used on boot, package replace and app start). */
    fun rescheduleAll(
        context: Context,
        alarms: List<AlarmRecord>,
    ): Int {
        var scheduled = 0
        for (alarm in alarms) {
            if (alarm.enabled) {
                if (schedule(context, alarm)) scheduled++
            } else {
                cancel(context, alarm.id)
            }
        }
        return scheduled
    }

    private fun scheduleAt(
        manager: AlarmManager,
        triggerAtMs: Long,
        pending: PendingIntent,
    ) {
        val exactAllowed = Build.VERSION.SDK_INT < Build.VERSION_CODES.S || manager.canScheduleExactAlarms()
        if (exactAllowed) {
            manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, pending)
        } else {
            scheduleInexact(manager, triggerAtMs, pending)
        }
    }

    private fun scheduleInexact(
        manager: AlarmManager,
        triggerAtMs: Long,
        pending: PendingIntent,
    ) {
        manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, pending)
    }

    private fun alarmPendingIntent(
        context: Context,
        alarm: AlarmRecord,
        flags: Int,
    ): PendingIntent {
        val intent =
            baseIntent(context, alarm.id).apply {
                putExtra(EXTRA_ALARM_LABEL, alarm.label)
                putExtra(EXTRA_SOURCE_TYPE, alarm.sourceType)
                putExtra(EXTRA_SOURCE_REF, alarm.sourceRef)
                putExtra(EXTRA_FADE_SECONDS, alarm.fadeSeconds)
            }
        return PendingIntent.getBroadcast(
            context,
            requestCodeFor(alarm.id),
            intent,
            flags or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun baseIntent(
        context: Context,
        alarmId: String,
    ): Intent =
        Intent(context, AlarmReceiver::class.java).apply {
            action = ACTION_ALARM
            putExtra(EXTRA_ALARM_ID, alarmId)
        }
}
