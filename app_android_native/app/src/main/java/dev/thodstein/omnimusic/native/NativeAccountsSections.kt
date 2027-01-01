@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package dev.thodstein.omnimusic.native

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.media3.session.MediaController
import dev.thodstein.omnimusic.core.NativeTrack
import dev.thodstein.omnimusic.nativeclient.R
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/**
 * Spotify account section: WebView/manual sign-in, profile, liked songs and playlist import,
 * recommendations from local Spotify seeds, like/unlike writes and the Canvas art toggle.
 */
@Composable
internal fun SpotifySection(
    core: OmniCore,
    controller: MediaController?,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val db = remember { OmniDatabase.get(context) }

    var status by remember { mutableStateOf(AccountsStatus().spotify) }
    var spDc by remember { mutableStateOf("") }
    var spKey by remember { mutableStateOf("") }
    var webLogin by remember { mutableStateOf(false) }
    var likedTracks by remember { mutableStateOf<List<NativeTrack>>(emptyList()) }
    var recommended by remember { mutableStateOf<List<NativeTrack>>(emptyList()) }
    var playlists by remember { mutableStateOf<List<RemotePlaylistInfo>>(emptyList()) }
    var canvasEnabled by remember { mutableStateOf(NativeFeatureSettings.spotifyCanvasEnabled(context)) }
    var busy by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }

    suspend fun refreshStatus() {
        NativeAccountsStore.status(core).fold(
            onSuccess = { parsed -> status = parsed.spotify },
            onFailure = { errorText = it.message },
        )
    }

    LaunchedEffect(Unit) { refreshStatus() }

    fun report(message: String) {
        errorText = message
        onMessage(message)
    }

    fun runBusy(block: suspend () -> Unit) {
        if (busy) return
        busy = true
        errorText = null
        scope.launch {
            try {
                block()
            } catch (e: CancellationException) {
                throw e
            } catch (t: Throwable) {
                report(t.message ?: context.getString(R.string.accounts_status_off))
            } finally {
                busy = false
            }
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        HorizontalDivider()
        Text(
            stringResource(R.string.spotify_section_title),
            style = MaterialTheme.typography.titleMedium,
        )
        Text(
            stringResource(R.string.accounts_hint),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        val spotifyName = status.displayName ?: status.userId
        Text(
            text =
                when {
                    !spotifyName.isNullOrBlank() ->
                        stringResource(R.string.accounts_status_connected, spotifyName)
                    status.configured -> stringResource(R.string.accounts_status_configured)
                    else -> stringResource(R.string.accounts_status_off)
                },
            style = MaterialTheme.typography.bodySmall,
        )
        status.error?.takeIf { it.isNotBlank() }?.let { ScreenErrorText(it) }
        if (busy) {
            CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(
                onClick = { webLogin = true },
                enabled = !busy,
                modifier = Modifier.weight(1f),
            ) { Text(stringResource(R.string.web_login_open_spotify), maxLines = 1) }
            OutlinedButton(
                onClick = {
                    runBusy {
                        core.spotifyProfile().fold(
                            onSuccess = {
                                refreshStatus()
                                onMessage(context.getString(R.string.accounts_profile_updated))
                            },
                            onFailure = { report(it.message ?: context.getString(R.string.accounts_status_off)) },
                        )
                    }
                },
                enabled = !busy && status.configured,
                modifier = Modifier.weight(1f),
            ) { Text(stringResource(R.string.accounts_refresh_status), maxLines = 1) }
        }
        Text(
            stringResource(R.string.web_login_manual_toggle),
            style = MaterialTheme.typography.labelMedium,
        )
        OutlinedTextField(
            value = spDc,
            onValueChange = { spDc = it },
            label = { Text(stringResource(R.string.spotify_sp_dc_label)) },
            visualTransformation = PasswordVisualTransformation(),
            singleLine = true,
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = spKey,
            onValueChange = { spKey = it },
            label = { Text(stringResource(R.string.spotify_sp_key_label)) },
            visualTransformation = PasswordVisualTransformation(),
            singleLine = true,
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(
                onClick = {
                    val dc = spDc.trim()
                    val key = spKey.trim()
                    if (dc.isEmpty()) {
                        errorText = context.getString(R.string.web_login_no_credentials)
                        return@OutlinedButton
                    }
                    runBusy {
                        NativeAccountsStore.loginSpotify(context, core, dc, key).fold(
                            onSuccess = {
                                spDc = ""
                                spKey = ""
                                refreshStatus()
                                onMessage(context.getString(R.string.accounts_logged_in))
                            },
                            onFailure = { report(it.message ?: context.getString(R.string.web_login_no_credentials)) },
                        )
                    }
                },
                enabled = !busy && spDc.isNotBlank(),
                modifier = Modifier.weight(1f),
            ) { Text(stringResource(R.string.spotify_login_action), maxLines = 1) }
            OutlinedButton(
                onClick = {
                    runBusy {
                        NativeAccountsStore.logoutSpotify(context, core).fold(
                            onSuccess = { parsed ->
                                status = parsed.spotify
                                onMessage(context.getString(R.string.accounts_logged_out))
                            },
                            onFailure = { report(it.message ?: context.getString(R.string.accounts_status_off)) },
                        )
                    }
                },
                enabled = !busy && status.configured,
                modifier = Modifier.weight(1f),
            ) { Text(stringResource(R.string.spotify_logout_action), maxLines = 1) }
        }

        // Canvas art toggle
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    stringResource(R.string.spotify_canvas_toggle),
                    style = MaterialTheme.typography.titleSmall,
                )
                Text(
                    stringResource(R.string.spotify_canvas_hint),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Switch(
                checked = canvasEnabled,
                onCheckedChange = { checked ->
                    canvasEnabled = checked
                    NativeFeatureSettings.setSpotifyCanvasEnabled(context, checked)
                },
            )
        }

        // Liked songs import
        OutlinedButton(
            onClick = {
                runBusy {
                    core.spotifySavedTracksJson().fold(
                        onSuccess = { raw ->
                            val parsed = parseNativeTracksJson(raw)
                            likedTracks = parsed
                            if (parsed.isEmpty()) {
                                report(context.getString(R.string.deezer_lib_no_tracks))
                            } else {
                                val result =
                                    saveTracksToLocalPlaylist(
                                        db = db,
                                        name = context.getString(R.string.spotify_liked_playlist_name),
                                        description = null,
                                        tracks = parsed,
                                    )
                                onMessage(context.getString(R.string.spotify_imported_count, result.added))
                                refreshStatus()
                            }
                        },
                        onFailure = { report(it.message ?: context.getString(R.string.accounts_status_off)) },
                    )
                }
            },
            enabled = !busy && status.configured,
            modifier = Modifier.fillMaxWidth(),
        ) { Text(stringResource(R.string.spotify_import_saved), maxLines = 1) }
        likedTracks.forEachIndexed { index, track ->
            val trackId = remoteHintId(track, "spotify")
            val artists =
                track.artists.joinToString(", ").ifBlank {
                    stringResource(R.string.unknown_artist)
                }
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(track.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(
                        artists,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                TextButton(
                    onClick = { playTrackQueueOn(controller, context, likedTracks, index) },
                    enabled = controller != null,
                ) { Text(stringResource(R.string.common_play), maxLines = 1) }
                TextButton(
                    onClick = {
                        val id = trackId ?: return@TextButton
                        runBusy {
                            core.spotifySetSaved(id, saved = false).fold(
                                onSuccess = { onMessage(context.getString(R.string.accounts_profile_updated)) },
                                onFailure = { report(it.message ?: context.getString(R.string.accounts_status_off)) },
                            )
                        }
                    },
                    enabled = !busy && trackId != null,
                ) { Text(stringResource(R.string.spotify_unset_saved), maxLines = 1) }
            }
        }

        // Playlists
        OutlinedButton(
            onClick = {
                runBusy {
                    core.spotifyPlaylistsJson().fold(
                        onSuccess = { raw ->
                            val parsed = parseRemotePlaylists(raw)
                            playlists = parsed
                            if (parsed.isEmpty()) {
                                report(context.getString(R.string.spotify_playlists_empty))
                            }
                        },
                        onFailure = { report(it.message ?: context.getString(R.string.accounts_status_off)) },
                    )
                }
            },
            enabled = !busy && status.configured,
            modifier = Modifier.fillMaxWidth(),
        ) { Text(stringResource(R.string.spotify_playlists_load), maxLines = 1) }
        playlists.forEach { playlist ->
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = playlist.name + (playlist.trackCount?.let { " ($it)" } ?: ""),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    playlist.owner?.takeIf { it.isNotBlank() }?.let { owner ->
                        Text(
                            text = owner,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                TextButton(
                    onClick = {
                        runBusy {
                            core.spotifyPlaylistTracksJson(playlist.id).fold(
                                onSuccess = { raw ->
                                    val tracks = parseNativeTracksJson(raw)
                                    if (tracks.isEmpty()) {
                                        report(context.getString(R.string.deezer_lib_no_tracks))
                                    } else {
                                        val result =
                                            saveTracksToLocalPlaylist(
                                                db = db,
                                                name =
                                                    context.getString(
                                                        R.string.spotify_playlist_import_name_fmt,
                                                        playlist.name,
                                                    ),
                                                description = playlist.description,
                                                tracks = tracks,
                                            )
                                        onMessage(
                                            context.getString(
                                                R.string.spotify_playlist_imported,
                                                playlist.name,
                                                result.added,
                                                result.total,
                                            ),
                                        )
                                    }
                                },
                                onFailure = {
                                    report(it.message ?: context.getString(R.string.accounts_status_off))
                                },
                            )
                        }
                    },
                    enabled = !busy,
                ) { Text(stringResource(R.string.spotify_playlist_import), maxLines = 1) }
            }
        }

        // Recommendations from local Spotify seeds
        OutlinedButton(
            onClick = {
                val seeds =
                    selectSpotifySeeds(
                        LibraryStore.favorites().map { LibraryStore.mediaItemToTrackRecord(it).sourceHints },
                    )
                if (seeds.isEmpty()) {
                    report(context.getString(R.string.spotify_recommendations_no_seed))
                    return@OutlinedButton
                }
                runBusy {
                    core
                        .spotifyRecommendationsJson(
                            seedTracks = seeds,
                            seedArtists = emptyList(),
                            limit = 20u,
                        ).fold(
                            onSuccess = { raw ->
                                val parsed = parseNativeTracksJson(raw)
                                recommended = parsed
                                if (parsed.isEmpty()) {
                                    report(context.getString(R.string.deezer_lib_no_tracks))
                                } else {
                                    onMessage(
                                        context.getString(R.string.spotify_recommendations_done, parsed.size),
                                    )
                                }
                            },
                            onFailure = { report(it.message ?: context.getString(R.string.accounts_status_off)) },
                        )
                }
            },
            enabled = !busy && status.configured,
            modifier = Modifier.fillMaxWidth(),
        ) { Text(stringResource(R.string.spotify_recommendations), maxLines = 1) }
        recommended.forEachIndexed { index, track ->
            val trackId = remoteHintId(track, "spotify")
            val artists =
                track.artists.joinToString(", ").ifBlank {
                    stringResource(R.string.unknown_artist)
                }
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(track.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(
                        artists,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                TextButton(
                    onClick = { playTrackQueueOn(controller, context, recommended, index) },
                    enabled = controller != null,
                ) { Text(stringResource(R.string.common_play), maxLines = 1) }
                TextButton(
                    onClick = {
                        val id = trackId ?: return@TextButton
                        runBusy {
                            core.spotifySetSaved(id, saved = true).fold(
                                onSuccess = { onMessage(context.getString(R.string.accounts_profile_updated)) },
                                onFailure = { report(it.message ?: context.getString(R.string.accounts_status_off)) },
                            )
                        }
                    },
                    enabled = !busy && trackId != null,
                ) { Text(stringResource(R.string.spotify_set_saved), maxLines = 1) }
            }
        }
        errorText?.let { ScreenErrorText(it) }
    }

    if (webLogin) {
        WebLoginDialog(
            target = WebLoginTarget.SPOTIFY,
            core = core,
            onClose = {
                webLogin = false
                scope.launch { refreshStatus() }
            },
            onMessage = { message ->
                onMessage(message)
                scope.launch { refreshStatus() }
            },
        )
    }
}

/**
 * YouTube Music account section: WebView/manual cookie sign-in, profile, liked songs, playlists
 * and history import into local playlists, plus like/unlike writes for imported tracks.
 */
@Composable
internal fun YoutubeAccountSection(
    core: OmniCore,
    controller: MediaController?,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val db = remember { OmniDatabase.get(context) }

    var status by remember { mutableStateOf(AccountsStatus().youtube) }
    var cookie by remember { mutableStateOf("") }
    var webLogin by remember { mutableStateOf(false) }
    var likedTracks by remember { mutableStateOf<List<NativeTrack>>(emptyList()) }
    var playlists by remember { mutableStateOf<List<RemotePlaylistInfo>>(emptyList()) }
    var busy by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }

    suspend fun refreshStatus() {
        NativeAccountsStore.status(core).fold(
            onSuccess = { parsed -> status = parsed.youtube },
            onFailure = { errorText = it.message },
        )
    }

    LaunchedEffect(Unit) { refreshStatus() }

    fun report(message: String) {
        errorText = message
        onMessage(message)
    }

    fun runBusy(block: suspend () -> Unit) {
        if (busy) return
        busy = true
        errorText = null
        scope.launch {
            try {
                block()
            } catch (e: CancellationException) {
                throw e
            } catch (t: Throwable) {
                report(t.message ?: context.getString(R.string.accounts_status_off))
            } finally {
                busy = false
            }
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        HorizontalDivider()
        Text(
            stringResource(R.string.youtube_section_title),
            style = MaterialTheme.typography.titleMedium,
        )
        val youtubeName = status.name
        Text(
            text =
                when {
                    !youtubeName.isNullOrBlank() ->
                        stringResource(R.string.accounts_status_connected, youtubeName)
                    status.configured -> stringResource(R.string.accounts_status_configured)
                    else -> stringResource(R.string.accounts_status_off)
                },
            style = MaterialTheme.typography.bodySmall,
        )
        status.error?.takeIf { it.isNotBlank() }?.let { ScreenErrorText(it) }
        if (busy) {
            CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(
                onClick = { webLogin = true },
                enabled = !busy,
                modifier = Modifier.weight(1f),
            ) { Text(stringResource(R.string.web_login_open_youtube), maxLines = 1) }
            OutlinedButton(
                onClick = {
                    runBusy {
                        core.youtubeProfile().fold(
                            onSuccess = {
                                refreshStatus()
                                onMessage(context.getString(R.string.accounts_profile_updated))
                            },
                            onFailure = { report(it.message ?: context.getString(R.string.accounts_status_off)) },
                        )
                    }
                },
                enabled = !busy && status.configured,
                modifier = Modifier.weight(1f),
            ) { Text(stringResource(R.string.accounts_refresh_status), maxLines = 1) }
        }
        OutlinedTextField(
            value = cookie,
            onValueChange = { cookie = it },
            label = { Text(stringResource(R.string.youtube_cookie_label)) },
            visualTransformation = PasswordVisualTransformation(),
            singleLine = true,
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(
                onClick = {
                    val value = cookie.trim()
                    if (value.isEmpty()) {
                        errorText = context.getString(R.string.web_login_no_credentials)
                        return@OutlinedButton
                    }
                    runBusy {
                        NativeAccountsStore.loginYoutube(context, core, value).fold(
                            onSuccess = {
                                cookie = ""
                                refreshStatus()
                                onMessage(context.getString(R.string.accounts_logged_in))
                            },
                            onFailure = { report(it.message ?: context.getString(R.string.web_login_no_credentials)) },
                        )
                    }
                },
                enabled = !busy && cookie.isNotBlank(),
                modifier = Modifier.weight(1f),
            ) { Text(stringResource(R.string.youtube_login_action), maxLines = 1) }
            OutlinedButton(
                onClick = {
                    runBusy {
                        NativeAccountsStore.logoutYoutube(context, core).fold(
                            onSuccess = { parsed ->
                                status = parsed.youtube
                                onMessage(context.getString(R.string.accounts_logged_out))
                            },
                            onFailure = { report(it.message ?: context.getString(R.string.accounts_status_off)) },
                        )
                    }
                },
                enabled = !busy && status.configured,
                modifier = Modifier.weight(1f),
            ) { Text(stringResource(R.string.youtube_logout_action), maxLines = 1) }
        }

        OutlinedButton(
            onClick = {
                runBusy {
                    core.youtubeLikedSongsJson().fold(
                        onSuccess = { raw ->
                            val parsed = parseNativeTracksJson(raw)
                            likedTracks = parsed
                            if (parsed.isEmpty()) {
                                report(context.getString(R.string.deezer_lib_no_tracks))
                            } else {
                                val result =
                                    saveTracksToLocalPlaylist(
                                        db = db,
                                        name = context.getString(R.string.youtube_liked_playlist_name),
                                        description = null,
                                        tracks = parsed,
                                    )
                                onMessage(context.getString(R.string.youtube_liked_imported, result.added))
                            }
                        },
                        onFailure = { report(it.message ?: context.getString(R.string.accounts_status_off)) },
                    )
                }
            },
            enabled = !busy && status.configured,
            modifier = Modifier.fillMaxWidth(),
        ) { Text(stringResource(R.string.youtube_import_liked), maxLines = 1) }
        likedTracks.forEachIndexed { index, track ->
            val videoId = youtubeVideoId(track)
            val artists =
                track.artists.joinToString(", ").ifBlank {
                    stringResource(R.string.unknown_artist)
                }
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(track.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(
                        artists,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                TextButton(
                    onClick = { playTrackQueueOn(controller, context, likedTracks, index) },
                    enabled = controller != null,
                ) { Text(stringResource(R.string.common_play), maxLines = 1) }
                TextButton(
                    onClick = {
                        val id = videoId ?: return@TextButton
                        runBusy {
                            core.youtubeSetLiked(id, liked = false).fold(
                                onSuccess = { onMessage(context.getString(R.string.accounts_profile_updated)) },
                                onFailure = { report(it.message ?: context.getString(R.string.accounts_status_off)) },
                            )
                        }
                    },
                    enabled = !busy && videoId != null,
                ) { Text(stringResource(R.string.youtube_unset_liked), maxLines = 1) }
                TextButton(
                    onClick = {
                        val id = videoId ?: return@TextButton
                        runBusy {
                            core.youtubeSetLiked(id, liked = true).fold(
                                onSuccess = { onMessage(context.getString(R.string.accounts_profile_updated)) },
                                onFailure = { report(it.message ?: context.getString(R.string.accounts_status_off)) },
                            )
                        }
                    },
                    enabled = !busy && videoId != null,
                ) { Text(stringResource(R.string.youtube_set_liked), maxLines = 1) }
            }
        }

        OutlinedButton(
            onClick = {
                runBusy {
                    core.youtubePlaylistsJson().fold(
                        onSuccess = { raw ->
                            val parsed = parseRemotePlaylists(raw)
                            playlists = parsed
                            if (parsed.isEmpty()) {
                                report(context.getString(R.string.youtube_playlists_empty))
                            }
                        },
                        onFailure = { report(it.message ?: context.getString(R.string.accounts_status_off)) },
                    )
                }
            },
            enabled = !busy && status.configured,
            modifier = Modifier.fillMaxWidth(),
        ) { Text(stringResource(R.string.youtube_playlists_load), maxLines = 1) }
        playlists.forEach { playlist ->
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = playlist.name + (playlist.trackCount?.let { " ($it)" } ?: ""),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    playlist.description?.takeIf { it.isNotBlank() }?.let { description ->
                        Text(
                            text = description,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                TextButton(
                    onClick = {
                        runBusy {
                            core.youtubePlaylistTracksJson(playlist.id).fold(
                                onSuccess = { raw ->
                                    val tracks = parseNativeTracksJson(raw)
                                    if (tracks.isEmpty()) {
                                        report(context.getString(R.string.deezer_lib_no_tracks))
                                    } else {
                                        val result =
                                            saveTracksToLocalPlaylist(
                                                db = db,
                                                name =
                                                    context.getString(
                                                        R.string.youtube_playlist_import_name_fmt,
                                                        playlist.name,
                                                    ),
                                                description = playlist.description,
                                                tracks = tracks,
                                            )
                                        onMessage(
                                            context.getString(
                                                R.string.spotify_playlist_imported,
                                                playlist.name,
                                                result.added,
                                                result.total,
                                            ),
                                        )
                                    }
                                },
                                onFailure = {
                                    report(it.message ?: context.getString(R.string.accounts_status_off))
                                },
                            )
                        }
                    },
                    enabled = !busy,
                ) { Text(stringResource(R.string.youtube_playlist_import), maxLines = 1) }
            }
        }

        OutlinedButton(
            onClick = {
                runBusy {
                    core.youtubeHistoryJson().fold(
                        onSuccess = { raw ->
                            val parsed = parseNativeTracksJson(raw)
                            if (parsed.isEmpty()) {
                                report(context.getString(R.string.deezer_lib_no_tracks))
                            } else {
                                val result =
                                    saveTracksToLocalPlaylist(
                                        db = db,
                                        name = context.getString(R.string.youtube_history_playlist_name),
                                        description = null,
                                        tracks = parsed,
                                    )
                                onMessage(context.getString(R.string.youtube_history_done, result.added))
                            }
                        },
                        onFailure = { report(it.message ?: context.getString(R.string.accounts_status_off)) },
                    )
                }
            },
            enabled = !busy && status.configured,
            modifier = Modifier.fillMaxWidth(),
        ) { Text(stringResource(R.string.youtube_import_history), maxLines = 1) }
        errorText?.let { ScreenErrorText(it) }
    }

    if (webLogin) {
        WebLoginDialog(
            target = WebLoginTarget.YOUTUBE,
            core = core,
            onClose = {
                webLogin = false
                scope.launch { refreshStatus() }
            },
            onMessage = { message ->
                onMessage(message)
                scope.launch { refreshStatus() }
            },
        )
    }
}
