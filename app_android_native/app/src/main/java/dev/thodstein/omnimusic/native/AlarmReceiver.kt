package dev.thodstein.omnimusic.native

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.content.ContextCompat
import dev.thodstein.omnimusic.nativeclient.R
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Fires an AlarmManager alarm scheduled by [AlarmScheduler]:
 *
 * 1. marks today's date in `alarms.last_fired_date`;
 * 2. re-schedules the next occurrence (AlarmManager one-shot alarms do not repeat by themselves);
 * 3. posts a high-priority notification on the `omnimusic_alarms` channel whose content intent
 *    opens [MainActivity] with the `omnimusic://alarm?id=<id>` deep link;
 * 4. starts [PlaybackService] with [PlaybackService.ACTION_PLAY_ALARM] so the configured
 *    radio/track/wave source starts playing (with an optional volume fade-in).
 *
 * Missing `POST_NOTIFICATIONS` on Android 13+ is tolerated: the notification is dropped by the
 * system while playback still starts.
 */
class AlarmReceiver : BroadcastReceiver() {
    override fun onReceive(
        context: Context,
        intent: Intent,
    ) {
        if (intent.action != null && intent.action != AlarmScheduler.ACTION_ALARM) return
        val alarmId =
            intent.getStringExtra(AlarmScheduler.EXTRA_ALARM_ID)?.trim()?.takeIf { it.isNotEmpty() }
                ?: return
        val appContext = context.applicationContext
        val label =
            intent.getStringExtra(AlarmScheduler.EXTRA_ALARM_LABEL)?.trim()?.takeIf { it.isNotEmpty() }
                ?: appContext.getString(R.string.alarm_default_label)
        val sourceType =
            intent.getStringExtra(AlarmScheduler.EXTRA_SOURCE_TYPE)?.trim()?.takeIf { it.isNotEmpty() }
                ?: "wave"
        val sourceRef = intent.getStringExtra(AlarmScheduler.EXTRA_SOURCE_REF)?.trim()?.takeIf { it.isNotEmpty() }
        val fadeSeconds =
            intent.getIntExtra(AlarmScheduler.EXTRA_FADE_SECONDS, 0).coerceIn(0, MAX_FADE_SECONDS)

        val db = runCatching { OmniDatabase.get(appContext) }.getOrNull()
        if (db != null) {
            val today = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date())
            runCatching { db.markAlarmFired(alarmId, today) }
            val stored =
                runCatching { db.listAlarms() }.getOrDefault(emptyList()).firstOrNull { it.id == alarmId }
            if (stored != null && stored.enabled) {
                AlarmScheduler.schedule(appContext, stored)
            }
        }

        NativeNotifications.showAlarmNotification(
            appContext,
            alarmId,
            label,
            sourceType,
            sourceRef,
            fadeSeconds,
        )

        val playIntent =
            Intent(appContext, PlaybackService::class.java).apply {
                action = PlaybackService.ACTION_PLAY_ALARM
                putExtra(AlarmScheduler.EXTRA_ALARM_ID, alarmId)
                putExtra(AlarmScheduler.EXTRA_ALARM_LABEL, label)
                putExtra(AlarmScheduler.EXTRA_SOURCE_TYPE, sourceType)
                putExtra(AlarmScheduler.EXTRA_SOURCE_REF, sourceRef)
                putExtra(AlarmScheduler.EXTRA_FADE_SECONDS, fadeSeconds)
            }
        val started = runCatching { ContextCompat.startForegroundService(appContext, playIntent) }.isSuccess
        if (!started) {
            runCatching { appContext.startService(playIntent) }
        }
    }

    companion object {
        private const val MAX_FADE_SECONDS = 300
    }
}
