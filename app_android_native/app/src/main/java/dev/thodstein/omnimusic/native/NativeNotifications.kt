package dev.thodstein.omnimusic.native

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.core.app.NotificationCompat
import dev.thodstein.omnimusic.nativeclient.R

/**
 * Notification channels and builders for the native client (framework + AndroidX Core only, no GMS).
 *
 * - [CHANNEL_ALARMS] (`omnimusic_alarms`) is a high-importance channel for ringing alarms.
 * - [CHANNEL_PLAYBACK] (`omnimusic_playback`) is a low-importance channel used only as a transient
 *   foreground-service notification when the Quick Settings tile or an alarm starts
 *   [PlaybackService]; Media3 replaces it with its media notification once playback begins.
 *
 * Posting requires `POST_NOTIFICATIONS` on Android 13+; without it the system silently drops the
 * notification while calls still succeed, so callers never crash.
 */
internal object NativeNotifications {
    const val CHANNEL_ALARMS = "omnimusic_alarms"
    const val CHANNEL_PLAYBACK = "omnimusic_playback"
    const val ALARM_NOTIFICATION_ID = 7101
    const val PLAYBACK_NOTIFICATION_ID = 7102
    private const val ALARM_DEEP_LINK = "omnimusic://alarm"

    fun ensureAlarmChannel(context: Context) {
        val manager =
            context.applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return
        if (manager.getNotificationChannel(CHANNEL_ALARMS) != null) return
        val channel =
            NotificationChannel(
                CHANNEL_ALARMS,
                context.getString(R.string.alarm_notification_channel_name),
                NotificationManager.IMPORTANCE_HIGH,
            ).apply {
                description = context.getString(R.string.alarm_notification_channel_description)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                enableVibration(true)
            }
        runCatching { manager.createNotificationChannel(channel) }
    }

    fun ensurePlaybackChannel(context: Context) {
        val manager =
            context.applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return
        if (manager.getNotificationChannel(CHANNEL_PLAYBACK) != null) return
        val channel =
            NotificationChannel(
                CHANNEL_PLAYBACK,
                context.getString(R.string.playback_notification_channel_name),
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = context.getString(R.string.playback_notification_channel_description)
                setShowBadge(false)
            }
        runCatching { manager.createNotificationChannel(channel) }
    }

    fun buildAlarmNotification(
        context: Context,
        alarmId: String,
        label: String,
        sourceType: String,
        sourceRef: String?,
        fadeSeconds: Int,
    ): Notification {
        ensureAlarmChannel(context)
        val contentIntent = alarmContentIntent(context, alarmId, label, sourceType, sourceRef, fadeSeconds)
        return NotificationCompat
            .Builder(context, CHANNEL_ALARMS)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(label)
            .setContentText(context.getString(R.string.alarm_notification_text))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setAutoCancel(true)
            .setWhen(System.currentTimeMillis())
            .setShowWhen(true)
            .setContentIntent(contentIntent)
            .build()
    }

    fun showAlarmNotification(
        context: Context,
        alarmId: String,
        label: String,
        sourceType: String,
        sourceRef: String?,
        fadeSeconds: Int,
    ) {
        val appContext = context.applicationContext
        val manager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val notification =
            buildAlarmNotification(appContext, alarmId, label, sourceType, sourceRef, fadeSeconds)
        runCatching { manager.notify(ALARM_NOTIFICATION_ID, notification) }
    }

    fun startAlarmForeground(
        service: Service,
        alarmId: String,
        label: String,
        sourceType: String,
        sourceRef: String?,
        fadeSeconds: Int,
    ) {
        val notification =
            buildAlarmNotification(service, alarmId, label, sourceType, sourceRef, fadeSeconds)
        runCatching { service.startForeground(ALARM_NOTIFICATION_ID, notification) }
    }

    fun buildPlaybackNotification(context: Context): Notification {
        ensurePlaybackChannel(context)
        val openIntent =
            Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
        val contentIntent =
            PendingIntent.getActivity(
                context,
                PLAYBACK_NOTIFICATION_ID,
                openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        return NotificationCompat
            .Builder(context, CHANNEL_PLAYBACK)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(context.getString(R.string.app_name))
            .setContentText(context.getString(R.string.playback_notification_text))
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_TRANSPORT)
            .setSilent(true)
            .setOngoing(true)
            .setContentIntent(contentIntent)
            .build()
    }

    fun startPlaybackForeground(service: Service) {
        val notification = buildPlaybackNotification(service)
        runCatching { service.startForeground(PLAYBACK_NOTIFICATION_ID, notification) }
    }

    /** Removes the transient playback foreground notification so no dangling entry remains. */
    fun cancelPlaybackNotification(context: Context) {
        val manager =
            context.applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return
        runCatching { manager.cancel(PLAYBACK_NOTIFICATION_ID) }
    }

    private fun alarmContentIntent(
        context: Context,
        alarmId: String,
        label: String,
        sourceType: String,
        sourceRef: String?,
        fadeSeconds: Int,
    ): PendingIntent {
        val deepLinkUri = Uri.parse("$ALARM_DEEP_LINK?id=${Uri.encode(alarmId)}")
        val intent =
            Intent(Intent.ACTION_VIEW, deepLinkUri).apply {
                setClass(context, MainActivity::class.java)
                addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                putExtra(AlarmScheduler.EXTRA_ALARM_ID, alarmId)
                putExtra(AlarmScheduler.EXTRA_ALARM_LABEL, label)
                putExtra(AlarmScheduler.EXTRA_SOURCE_TYPE, sourceType)
                putExtra(AlarmScheduler.EXTRA_SOURCE_REF, sourceRef)
                putExtra(AlarmScheduler.EXTRA_FADE_SECONDS, fadeSeconds)
            }
        return PendingIntent.getActivity(
            context,
            AlarmScheduler.requestCodeFor("alarm-notification:$alarmId"),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}
