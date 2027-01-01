@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package dev.thodstein.omnimusic.native

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import android.graphics.Color as AndroidColor

/**
 * Spotify Canvas backdrop: resolves the looping Canvas video URL for [spotifyTrackId] through the
 * Rust core and plays it muted, looping, without controls and without intercepting touches.
 *
 * Renders nothing when Canvas is unavailable (the caller keeps its normal background) and
 * releases the ExoPlayer when the track changes or the composable leaves the composition.
 */
@Composable
internal fun SpotifyCanvasBackdrop(
    core: OmniCore,
    spotifyTrackId: String?,
    modifier: Modifier = Modifier,
) {
    val id = spotifyTrackId?.trim().orEmpty()
    var canvasUrl by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(id) {
        canvasUrl = null
        if (id.isEmpty()) return@LaunchedEffect
        val resolved =
            core.spotifyCanvasUrl(id).getOrNull()
        canvasUrl = validateHttpUrl(resolved)
    }

    val url = canvasUrl
    if (url != null && id.isNotEmpty()) {
        CanvasVideoPlayer(url = url, modifier = modifier)
    }
}

@Composable
private fun CanvasVideoPlayer(
    url: String,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    var player by remember { mutableStateOf<ExoPlayer?>(null) }

    DisposableEffect(url) {
        val exo = ExoPlayer.Builder(context).build()
        exo.volume = 0f
        exo.repeatMode = Player.REPEAT_MODE_ONE
        exo.setMediaItem(MediaItem.fromUri(url))
        exo.prepare()
        exo.playWhenReady = true
        player = exo
        onDispose {
            player = null
            exo.release()
        }
    }

    Box(modifier = modifier) {
        val active = player
        if (active != null) {
            AndroidView(
                modifier = Modifier.fillMaxSize(),
                factory = { viewContext ->
                    PlayerView(viewContext).apply {
                        useController = false
                        setShutterBackgroundColor(AndroidColor.TRANSPARENT)
                        setKeepContentOnPlayerReset(true)
                        // The Canvas is a backdrop only: never consume touches so the parent
                        // card keeps receiving gestures and scrolls normally.
                        setOnTouchListener { _, _ -> false }
                        isClickable = false
                        isFocusable = false
                        this.player = active
                    }
                },
                update = { view -> view.player = active },
            )
        }
    }
}
