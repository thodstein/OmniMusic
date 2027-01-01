package dev.thodstein.omnimusic.native

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.widget.RemoteViews
import androidx.core.content.ContextCompat
import dev.thodstein.omnimusic.nativeclient.R

/**
 * Pure state mapping for the home-screen widget (`omnimusic_widget` SharedPreferences).
 *
 * [PlaybackService] writes the current title/artist/playing flag on every media item transition
 * and play-state change; [OmniWidgetProvider] renders it into [R.layout.widget_omni].
 */
internal object OmniWidgetState {
    const val PREFS_NAME = "omnimusic_widget"
    const val KEY_TITLE = "title"
    const val KEY_ARTIST = "artist"
    const val KEY_IS_PLAYING = "is_playing"

    data class Snapshot(
        val title: String?,
        val artist: String?,
        val isPlaying: Boolean,
    )

    fun normalize(
        title: String?,
        artist: String?,
    ): Pair<String?, String?> = title?.trim()?.takeIf { it.isNotEmpty() } to artist?.trim()?.takeIf { it.isNotEmpty() }

    fun write(
        prefs: SharedPreferences,
        title: String?,
        artist: String?,
        isPlaying: Boolean,
    ) {
        val (cleanTitle, cleanArtist) = normalize(title, artist)
        val editor = prefs.edit()
        if (cleanTitle == null) editor.remove(KEY_TITLE) else editor.putString(KEY_TITLE, cleanTitle)
        if (cleanArtist == null) editor.remove(KEY_ARTIST) else editor.putString(KEY_ARTIST, cleanArtist)
        editor.putBoolean(KEY_IS_PLAYING, isPlaying)
        editor.apply()
    }

    fun read(prefs: SharedPreferences): Snapshot {
        val (title, artist) =
            normalize(prefs.getString(KEY_TITLE, null), prefs.getString(KEY_ARTIST, null))
        return Snapshot(
            title = title,
            artist = artist,
            isPlaying = prefs.getBoolean(KEY_IS_PLAYING, false),
        )
    }

    fun displayTitle(
        title: String?,
        emptyTitle: String,
    ): String = title?.trim()?.takeIf { it.isNotEmpty() } ?: emptyTitle

    fun displayArtist(
        artist: String?,
        emptyArtist: String,
    ): String = artist?.trim()?.takeIf { it.isNotEmpty() } ?: emptyArtist
}

/** True for the transport actions the widget forwards to [PlaybackService]. */
internal fun isTransportWidgetAction(action: String?): Boolean =
    action == PlaybackService.ACTION_WIDGET_PREV ||
        action == PlaybackService.ACTION_WIDGET_TOGGLE ||
        action == PlaybackService.ACTION_WIDGET_NEXT

/**
 * Payload-free security check for widget transport broadcasts: the action must be one of the
 * widget transport actions AND the intent must explicitly target a component of our own package.
 * Implicit or foreign-package intents are rejected even if they carry the same action string.
 */
internal fun isTrustedWidgetAction(
    intentComponentPackage: String?,
    ownPackage: String?,
    action: String?,
): Boolean =
    isTransportWidgetAction(action) &&
        !ownPackage.isNullOrBlank() &&
        intentComponentPackage == ownPackage

/**
 * Home-screen playback widget (framework [RemoteViews] only — no GMS, no extra dependencies).
 *
 * - The root opens [MainActivity].
 * - Prev / toggle / next send explicit broadcasts back to this receiver with
 *   [PlaybackService.ACTION_WIDGET_PREV], [PlaybackService.ACTION_WIDGET_TOGGLE] and
 *   [PlaybackService.ACTION_WIDGET_NEXT]; the receiver forwards them to [PlaybackService] via
 *   `startForegroundService`, where `onStartCommand` performs the transport action.
 * - Only explicit broadcasts from our own package are accepted for transport actions; the
 *   receiver is not exported and the manifest intent-filter only declares `APPWIDGET_UPDATE`.
 * - Content is rendered from the `omnimusic_widget` preferences written by [PlaybackService].
 */
class OmniWidgetProvider : AppWidgetProvider() {
    override fun onReceive(
        context: Context,
        intent: Intent,
    ) {
        val action = intent.action
        if (isTransportWidgetAction(action)) {
            if (isTrustedWidgetAction(intent.component?.packageName, context.packageName, action)) {
                forwardToPlaybackService(context, action)
            }
            return
        }
        super.onReceive(context, intent)
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val appContext = context.applicationContext
        val snapshot = currentSnapshot(appContext)
        for (appWidgetId in appWidgetIds) {
            appWidgetManager.updateAppWidget(appWidgetId, buildRemoteViews(appContext, snapshot))
        }
    }

    private fun forwardToPlaybackService(
        context: Context,
        action: String?,
    ) {
        if (action == null) return
        val appContext = context.applicationContext
        val intent = Intent(appContext, PlaybackService::class.java).setAction(action)
        // PlaybackService posts a transient foreground notification when it is not already
        // playing, so startForegroundService() never hits the five-second deadline.
        val started = runCatching { ContextCompat.startForegroundService(appContext, intent) }.isSuccess
        if (!started) {
            runCatching { appContext.startService(intent) }
        }
    }

    private fun currentSnapshot(context: Context): OmniWidgetState.Snapshot {
        val prefs =
            context.getSharedPreferences(OmniWidgetState.PREFS_NAME, Context.MODE_PRIVATE)
        return OmniWidgetState.read(prefs)
    }

    private fun buildRemoteViews(
        context: Context,
        snapshot: OmniWidgetState.Snapshot,
    ): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.widget_omni)
        views.setTextViewText(
            R.id.widget_title,
            OmniWidgetState.displayTitle(snapshot.title, context.getString(R.string.widget_no_track)),
        )
        views.setTextViewText(
            R.id.widget_artist,
            OmniWidgetState.displayArtist(snapshot.artist, context.getString(R.string.widget_idle_subtitle)),
        )
        views.setImageViewResource(
            R.id.widget_toggle,
            if (snapshot.isPlaying) {
                android.R.drawable.ic_media_pause
            } else {
                android.R.drawable.ic_media_play
            },
        )
        views.setContentDescription(
            R.id.widget_toggle,
            context.getString(if (snapshot.isPlaying) R.string.widget_pause else R.string.widget_play),
        )
        views.setContentDescription(R.id.widget_prev, context.getString(R.string.widget_prev))
        views.setContentDescription(R.id.widget_next, context.getString(R.string.widget_next))
        views.setOnClickPendingIntent(R.id.widget_root, openAppIntent(context))
        views.setOnClickPendingIntent(
            R.id.widget_prev,
            transportIntent(context, REQUEST_PREV, PlaybackService.ACTION_WIDGET_PREV),
        )
        views.setOnClickPendingIntent(
            R.id.widget_toggle,
            transportIntent(context, REQUEST_TOGGLE, PlaybackService.ACTION_WIDGET_TOGGLE),
        )
        views.setOnClickPendingIntent(
            R.id.widget_next,
            transportIntent(context, REQUEST_NEXT, PlaybackService.ACTION_WIDGET_NEXT),
        )
        return views
    }

    private fun openAppIntent(context: Context): PendingIntent {
        val intent =
            Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
        return PendingIntent.getActivity(
            context,
            REQUEST_OPEN,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun transportIntent(
        context: Context,
        requestCode: Int,
        action: String,
    ): PendingIntent {
        val intent = Intent(context, OmniWidgetProvider::class.java).setAction(action)
        return PendingIntent.getBroadcast(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    companion object {
        private const val REQUEST_OPEN = 7201
        private const val REQUEST_PREV = 7202
        private const val REQUEST_TOGGLE = 7203
        private const val REQUEST_NEXT = 7204

        /** Persists the widget snapshot and pushes it to every placed widget instance. */
        fun publishState(
            context: Context,
            title: String?,
            artist: String?,
            isPlaying: Boolean,
        ) {
            val appContext = context.applicationContext
            val prefs =
                appContext.getSharedPreferences(OmniWidgetState.PREFS_NAME, Context.MODE_PRIVATE)
            OmniWidgetState.write(prefs, title, artist, isPlaying)
            updateAll(appContext)
        }

        /** Re-renders every widget instance from the persisted snapshot. */
        fun updateAll(context: Context) {
            val appContext = context.applicationContext
            val manager = AppWidgetManager.getInstance(appContext)
            val ids = manager.getAppWidgetIds(ComponentName(appContext, OmniWidgetProvider::class.java))
            if (ids.isEmpty()) return
            val prefs =
                appContext.getSharedPreferences(OmniWidgetState.PREFS_NAME, Context.MODE_PRIVATE)
            val snapshot = OmniWidgetState.read(prefs)
            val provider = OmniWidgetProvider()
            for (appWidgetId in ids) {
                manager.updateAppWidget(appWidgetId, provider.buildRemoteViews(appContext, snapshot))
            }
        }
    }
}
