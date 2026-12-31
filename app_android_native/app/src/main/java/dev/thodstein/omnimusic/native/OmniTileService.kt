package dev.thodstein.omnimusic.native

import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import androidx.core.content.ContextCompat
import dev.thodstein.omnimusic.nativeclient.R
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.FlowCollector
import kotlinx.coroutines.launch

/**
 * Quick Settings tile toggling [PlaybackService] playback.
 *
 * - Tapping the tile starts the service with [PlaybackService.ACTION_TOGGLE_PLAYBACK]
 *   (pause while playing, play/resume otherwise).
 * - The tile reflects [PlaybackService.isPlayingFlow] while it is visible
 *   (`onStartListening`/`onStopListening`) and reads the current snapshot on add.
 * - The service is started through `startForegroundService` so the tap works from the background;
 *   PlaybackService posts a transient foreground notification immediately and Media3 replaces it
 *   with the media notification once playback begins.
 */
class OmniTileService : TileService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var collectJob: Job? = null

    override fun onStartListening() {
        super.onStartListening()
        publishTileState(PlaybackService.isPlaying)
        collectJob?.cancel()
        collectJob =
            scope.launch {
                PlaybackService.isPlayingFlow.collect(
                    object : FlowCollector<Boolean> {
                        override suspend fun emit(value: Boolean) {
                            publishTileState(value)
                        }
                    },
                )
            }
    }

    override fun onStopListening() {
        super.onStopListening()
        collectJob?.cancel()
        collectJob = null
    }

    override fun onTileAdded() {
        super.onTileAdded()
        publishTileState(PlaybackService.isPlaying)
    }

    override fun onClick() {
        super.onClick()
        val intent =
            Intent(this, PlaybackService::class.java).setAction(PlaybackService.ACTION_TOGGLE_PLAYBACK)
        val started = runCatching { ContextCompat.startForegroundService(this, intent) }.isSuccess
        if (!started) {
            runCatching { startService(intent) }
        }
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    private fun publishTileState(playing: Boolean) {
        val tile = qsTile ?: return
        tile.state = if (playing) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = getString(R.string.tile_label)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = getString(if (playing) R.string.tile_subtitle_playing else R.string.tile_subtitle_paused)
        }
        tile.contentDescription = getString(if (playing) R.string.tile_pause else R.string.tile_play)
        tile.icon = Icon.createWithResource(this, R.mipmap.ic_launcher)
        runCatching { tile.updateTile() }
    }
}
