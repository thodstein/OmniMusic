package dev.thodstein.omnimusic

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build

/** Shows the alarm notification and reschedules the next occurrence. GMS-free. */
class AlarmReceiver : BroadcastReceiver() {
    override fun onReceive(
        context: Context,
        intent: Intent,
    ) {
        if (intent.action != "dev.thodstein.omnimusic.ALARM_FIRED") return
        val id = intent.getStringExtra("id") ?: return
        val label = intent.getStringExtra("label") ?: "Будильник"
        val payload = intent.getStringExtra("payload") ?: ""
        val deepLink = "omnimusic://alarm?id=${Uri.encode(id)}"
        val openIntent =
            Intent(Intent.ACTION_VIEW, Uri.parse(deepLink), context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        val contentIntent =
            PendingIntent.getActivity(
                context,
                id.hashCode(),
                openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        val builder =
            if (Build.VERSION.SDK_INT >= 26) {
                android.app.Notification.Builder(context, AlarmScheduler.CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                android.app.Notification.Builder(context)
            }
        val notification =
            builder
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle(label)
                .setContentText(if (payload.isEmpty()) "OmniMusic будильник" else "Нажмите, чтобы включить")
                .setContentIntent(contentIntent)
                .setAutoCancel(true)
                .build()
        val manager = context.getSystemService(NotificationManager::class.java)
        try {
            manager.notify(id.hashCode(), notification)
        } catch (_: SecurityException) {
            // POST_NOTIFICATIONS not granted: the deep link still works when the app is opened.
        }
        AlarmScheduler.rescheduleNext(context, id)
    }
}
