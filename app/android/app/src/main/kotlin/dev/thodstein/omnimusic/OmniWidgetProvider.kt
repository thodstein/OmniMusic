package dev.thodstein.omnimusic

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.net.Uri
import android.view.KeyEvent
import android.widget.RemoteViews

/** Now-playing home-screen widget (text + transport buttons via MediaSession media keys). */
class OmniWidgetProvider : AppWidgetProvider() {
    companion object {
        const val PREFS = "omni_widget"
        const val ACTION_WIDGET_KEY = "dev.thodstein.omnimusic.WIDGET_KEY"
        const val EXTRA_KEY = "key"

        fun updateAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context) ?: return
            val ids = manager.getAppWidgetIds(ComponentName(context, OmniWidgetProvider::class.java))
            if (ids == null || ids.isEmpty()) return
            for (id in ids) {
                manager.updateAppWidget(id, buildViews(context))
            }
        }

        private fun buildViews(context: Context): RemoteViews {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val title = prefs.getString("title", "OmniMusic") ?: "OmniMusic"
            val artist = prefs.getString("artist", "Ничего не играет") ?: ""
            val playing = prefs.getBoolean("playing", false)
            val views = RemoteViews(context.packageName, R.layout.omni_widget)
            views.setTextViewText(R.id.widget_title, title)
            views.setTextViewText(R.id.widget_artist, artist)
            views.setImageViewResource(
                R.id.widget_play_pause,
                if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
            )
            val open = Intent(Intent.ACTION_VIEW, Uri.parse("omnimusic://library"), context, MainActivity::class.java)
            val openPending =
                PendingIntent.getActivity(
                    context,
                    1,
                    open,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
            views.setOnClickPendingIntent(R.id.widget_root, openPending)
            views.setOnClickPendingIntent(R.id.widget_prev, keyPending(context, 2, KeyEvent.KEYCODE_MEDIA_PREVIOUS))
            views.setOnClickPendingIntent(
                R.id.widget_play_pause,
                keyPending(context, 3, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE),
            )
            views.setOnClickPendingIntent(R.id.widget_next, keyPending(context, 4, KeyEvent.KEYCODE_MEDIA_NEXT))
            return views
        }

        private fun keyPending(
            context: Context,
            requestCode: Int,
            keyCode: Int,
        ): PendingIntent {
            val intent =
                Intent(context, WidgetKeyReceiver::class.java).apply {
                    action = ACTION_WIDGET_KEY
                    putExtra(EXTRA_KEY, keyCode)
                }
            return PendingIntent.getBroadcast(
                context,
                requestCode,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        for (id in appWidgetIds) {
            appWidgetManager.updateAppWidget(id, buildViews(context))
        }
    }

    override fun onEnabled(context: Context) {
        updateAll(context)
    }
}

class WidgetKeyReceiver : BroadcastReceiver() {
    override fun onReceive(
        context: Context,
        intent: Intent,
    ) {
        val key = intent.getIntExtra(OmniWidgetProvider.EXTRA_KEY, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
        val audio = context.getSystemService(AudioManager::class.java)
        audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, key))
        audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, key))
    }
}
