@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package dev.thodstein.omnimusic.native

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.media3.session.MediaController
import dev.thodstein.omnimusic.core.NativeTrack
import dev.thodstein.omnimusic.nativeclient.R
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/**
 * Deezer Flow tuners: loads `deezerFlowTunersJson`, lets the user pick a tuner and plays
 * `deezerFlowTracksWithTunerJson` for the selection (falls back to the default Flow when no tuner
 * is picked). Requires a signed-in Deezer session in the sources section.
 */
@Composable
internal fun DeezerFlowSection(
    core: OmniCore,
    controller: MediaController?,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var tuners by remember { mutableStateOf<List<DeezerFlowTuner>>(emptyList()) }
    var selectedTunerId by rememberSaveable { mutableStateOf("") }
    var tracks by remember { mutableStateOf<List<NativeTrack>>(emptyList()) }
    var busy by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }

    fun report(message: String) {
        errorText = message
        onMessage(message)
    }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        HorizontalDivider()
        Text(
            stringResource(R.string.deezer_section_title),
            style = MaterialTheme.typography.titleMedium,
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(
                onClick = {
                    if (busy) return@OutlinedButton
                    busy = true
                    errorText = null
                    scope.launch {
                        try {
                            core.deezerFlowTunersJson().fold(
                                onSuccess = { raw ->
                                    val parsed = parseDeezerFlowTuners(raw)
                                    tuners = parsed
                                    if (parsed.isEmpty()) {
                                        report(context.getString(R.string.deezer_flow_tuners_empty))
                                    } else {
                                        onMessage(
                                            context.getString(
                                                R.string.deezer_flow_tuners_loaded,
                                                parsed.size,
                                            ),
                                        )
                                        if (parsed.none { it.id == selectedTunerId }) {
                                            selectedTunerId = ""
                                        }
                                    }
                                },
                                onFailure = {
                                    report(
                                        it.message ?: context.getString(R.string.deezer_flow_tuners_empty),
                                    )
                                },
                            )
                        } catch (e: CancellationException) {
                            throw e
                        } finally {
                            busy = false
                        }
                    }
                },
                enabled = !busy,
                modifier = Modifier.weight(1f),
            ) {
                Text(stringResource(R.string.deezer_flow_tuners_load), maxLines = 1)
            }
            if (busy) {
                CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
            }
        }
        if (tuners.isNotEmpty()) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                FilterChip(
                    selected = selectedTunerId.isEmpty(),
                    onClick = { selectedTunerId = "" },
                    label = { Text(stringResource(R.string.deezer_flow_tuner_none), maxLines = 1) },
                )
            }
            tuners.forEach { tuner ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    FilterChip(
                        selected = selectedTunerId == tuner.id,
                        onClick = { selectedTunerId = tuner.id },
                        label = { Text(tuner.title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    )
                }
            }
        }
        OutlinedButton(
            onClick = {
                if (busy) return@OutlinedButton
                busy = true
                errorText = null
                scope.launch {
                    try {
                        core
                            .deezerFlowTracksWithTunerJson(
                                limit = 25u,
                                tuner = selectedTunerId.takeIf { it.isNotEmpty() },
                            ).fold(
                                onSuccess = { raw ->
                                    val parsed = parseNativeTracksJson(raw)
                                    tracks = parsed
                                    if (parsed.isEmpty()) {
                                        report(context.getString(R.string.deezer_lib_no_tracks))
                                    } else {
                                        onMessage(context.getString(R.string.deezer_flow_loaded, parsed.size))
                                        playTrackQueueOn(controller, context, parsed, 0)
                                    }
                                },
                                onFailure = {
                                    report(
                                        it.message ?: context.getString(R.string.deezer_flow_need_login),
                                    )
                                },
                            )
                    } catch (e: CancellationException) {
                        throw e
                    } finally {
                        busy = false
                    }
                }
            },
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        ) { Text(stringResource(R.string.deezer_flow_with_tuner)) }
        errorText?.let { ScreenErrorText(it) }
        tracks.forEachIndexed { index, track ->
            val artists =
                track.artists.joinToString(", ").ifBlank {
                    stringResource(R.string.unknown_artist)
                }
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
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
                    onClick = { playTrackQueueOn(controller, context, tracks, index) },
                    enabled = controller != null,
                ) { Text(stringResource(R.string.common_play), maxLines = 1) }
            }
        }
    }
}

/**
 * Deezer library actions: favorite import, playlist browsing/import, playlist creation, track
 * add/remove, like/unlike and the listen-log toggle. Every remote write uses the Deezer session
 * stored in the Rust runtime; secrets stay in [SecureSecretStore].
 */
@Composable
internal fun DeezerLibrarySection(
    core: OmniCore,
    controller: MediaController?,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val db = remember { OmniDatabase.get(context) }

    var favorites by remember { mutableStateOf<List<NativeTrack>>(emptyList()) }
    var playlists by remember { mutableStateOf<List<RemotePlaylistInfo>>(emptyList()) }
    var selectedPlaylistId by rememberSaveable { mutableStateOf("") }
    var playlistTracks by remember { mutableStateOf<List<NativeTrack>>(emptyList()) }
    var selectedIds by remember { mutableStateOf<Set<String>>(emptySet()) }
    var newPlaylistTitle by rememberSaveable { mutableStateOf("") }
    var logListen by remember { mutableStateOf(NativeFeatureSettings.deezerLogListenEnabled(context)) }
    var busy by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }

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
                report(t.message ?: context.getString(R.string.deezer_lib_need_login))
            } finally {
                busy = false
            }
        }
    }

    fun selectedTrackIds(): List<String> =
        sanitizeRemoteIds(
            playlistTracks.mapNotNull { track ->
                val id = remoteHintId(track, "deezer") ?: return@mapNotNull null
                id.takeIf { selectedIds.contains(it) }
            },
        )

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        HorizontalDivider()
        Text(
            stringResource(R.string.deezer_lib_log_listen),
            style = MaterialTheme.typography.titleSmall,
        )
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    stringResource(R.string.deezer_lib_log_listen_hint),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Switch(
                checked = logListen,
                onCheckedChange = { checked ->
                    logListen = checked
                    NativeFeatureSettings.setDeezerLogListenEnabled(context, checked)
                },
            )
        }

        // Favorites
        OutlinedButton(
            onClick = {
                runBusy {
                    core.deezerFetchFavoritesJson().fold(
                        onSuccess = { raw ->
                            val parsed = parseNativeTracksJson(raw)
                            favorites = parsed
                            if (parsed.isEmpty()) {
                                report(context.getString(R.string.deezer_lib_no_tracks))
                            } else {
                                val result =
                                    saveTracksToLocalPlaylist(
                                        db = db,
                                        name = context.getString(R.string.deezer_favorites_playlist_name),
                                        description = null,
                                        tracks = parsed,
                                    )
                                onMessage(context.getString(R.string.deezer_lib_imported_count, result.added))
                            }
                        },
                        onFailure = { report(it.message ?: context.getString(R.string.deezer_lib_need_login)) },
                    )
                }
            },
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        ) { Text(stringResource(R.string.deezer_lib_favorites_import), maxLines = 1) }

        // Playlists
        OutlinedButton(
            onClick = {
                runBusy {
                    core.deezerFetchPlaylistsJson().fold(
                        onSuccess = { raw ->
                            val parsed = parseRemotePlaylists(raw)
                            playlists = parsed
                            if (parsed.isEmpty()) {
                                report(context.getString(R.string.deezer_lib_playlists_empty))
                            }
                            if (parsed.none { it.id == selectedPlaylistId }) {
                                selectedPlaylistId = ""
                            }
                        },
                        onFailure = { report(it.message ?: context.getString(R.string.deezer_lib_need_login)) },
                    )
                }
            },
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        ) { Text(stringResource(R.string.deezer_lib_playlists_load), maxLines = 1) }

        if (playlists.isNotEmpty()) {
            Text(
                stringResource(R.string.deezer_lib_playlist_target),
                style = MaterialTheme.typography.labelMedium,
            )
            playlists.forEach { playlist ->
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text =
                                playlist.name +
                                    (playlist.trackCount?.let { " ($it)" } ?: ""),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        val subtitle =
                            listOfNotNull(
                                playlist.owner,
                                if (playlist.publicPlaylist == false) {
                                    "private"
                                } else {
                                    null
                                },
                            ).joinToString(" · ")
                        if (subtitle.isNotBlank()) {
                            Text(
                                text = subtitle,
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                    TextButton(
                        onClick = { selectedPlaylistId = playlist.id },
                    ) {
                        Text(if (selectedPlaylistId == playlist.id) "\u2713" else "\u25cb", maxLines = 1)
                    }
                    TextButton(
                        onClick = {
                            runBusy {
                                core.deezerFetchPlaylistTracksJson(playlist.id).fold(
                                    onSuccess = { raw ->
                                        val parsed = parseNativeTracksJson(raw)
                                        selectedPlaylistId = playlist.id
                                        playlistTracks = parsed
                                        selectedIds = emptySet()
                                        if (parsed.isEmpty()) {
                                            report(context.getString(R.string.deezer_lib_no_tracks))
                                        } else {
                                            onMessage(
                                                context.getString(
                                                    R.string.deezer_lib_playlist_tracks_loaded,
                                                    parsed.size,
                                                ),
                                            )
                                        }
                                    },
                                    onFailure = {
                                        report(
                                            it.message ?: context.getString(R.string.deezer_lib_need_login),
                                        )
                                    },
                                )
                            }
                        },
                        enabled = !busy,
                    ) { Text(stringResource(R.string.deezer_lib_playlist_tracks_load), maxLines = 1) }
                }
            }
        }

        if (playlistTracks.isNotEmpty()) {
            HorizontalDivider()
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(
                    onClick = {
                        selectedIds =
                            playlistTracks
                                .mapNotNull { remoteHintId(it, "deezer") }
                                .toSet()
                    },
                ) { Text(stringResource(R.string.deezer_lib_select_all), maxLines = 1) }
                OutlinedButton(onClick = { selectedIds = emptySet() }) {
                    Text(stringResource(R.string.deezer_lib_clear_selection), maxLines = 1)
                }
            }
            Text(
                stringResource(R.string.deezer_lib_select_hint),
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            playlistTracks.forEachIndexed { index, track ->
                val deezerId = remoteHintId(track, "deezer")
                val artists =
                    track.artists.joinToString(", ").ifBlank {
                        stringResource(R.string.unknown_artist)
                    }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Checkbox(
                        checked = deezerId != null && selectedIds.contains(deezerId),
                        enabled = deezerId != null,
                        onCheckedChange = { checked ->
                            if (deezerId != null) {
                                selectedIds =
                                    if (checked) {
                                        selectedIds + deezerId
                                    } else {
                                        selectedIds - deezerId
                                    }
                            }
                        },
                    )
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
                        onClick = { playTrackQueueOn(controller, context, playlistTracks, index) },
                        enabled = controller != null,
                    ) { Text(stringResource(R.string.common_play), maxLines = 1) }
                    TextButton(
                        onClick = {
                            val id = deezerId ?: return@TextButton
                            runBusy {
                                core.deezerSetFavorite(id, liked = true).fold(
                                    onSuccess = { onMessage(context.getString(R.string.deezer_lib_favorite_set)) },
                                    onFailure = {
                                        report(
                                            it.message ?: context.getString(R.string.deezer_lib_need_login),
                                        )
                                    },
                                )
                            }
                        },
                        enabled = !busy && deezerId != null,
                    ) { Text(stringResource(R.string.deezer_lib_set_favorite), maxLines = 1) }
                    TextButton(
                        onClick = {
                            val id = deezerId ?: return@TextButton
                            runBusy {
                                core.deezerSetFavorite(id, liked = false).fold(
                                    onSuccess = { onMessage(context.getString(R.string.deezer_lib_favorite_set)) },
                                    onFailure = {
                                        report(
                                            it.message ?: context.getString(R.string.deezer_lib_need_login),
                                        )
                                    },
                                )
                            }
                        },
                        enabled = !busy && deezerId != null,
                    ) { Text(stringResource(R.string.deezer_lib_unset_favorite), maxLines = 1) }
                }
            }
            OutlinedButton(
                onClick = {
                    val playlist = playlists.firstOrNull { it.id == selectedPlaylistId }
                    val name =
                        context.getString(
                            R.string.deezer_playlist_import_name_fmt,
                            playlist?.name?.takeIf { it.isNotBlank() } ?: selectedPlaylistId,
                        )
                    runBusy {
                        val result =
                            saveTracksToLocalPlaylist(db, name, playlist?.description, playlistTracks)
                        onMessage(context.getString(R.string.deezer_lib_imported_count, result.added))
                    }
                },
                enabled = !busy && playlistTracks.isNotEmpty(),
                modifier = Modifier.fillMaxWidth(),
            ) { Text(stringResource(R.string.deezer_lib_playlist_import), maxLines = 1) }
            OutlinedButton(
                onClick = {
                    val target = selectedPlaylistId
                    val ids = selectedTrackIds()
                    if (target.isEmpty() || ids.isEmpty()) return@OutlinedButton
                    runBusy {
                        core.deezerAddToPlaylist(target, ids).fold(
                            onSuccess = { onMessage(context.getString(R.string.deezer_lib_added_count, ids.size)) },
                            onFailure = { report(it.message ?: context.getString(R.string.deezer_lib_need_login)) },
                        )
                    }
                },
                enabled = !busy && selectedPlaylistId.isNotEmpty() && selectedIds.isNotEmpty(),
                modifier = Modifier.fillMaxWidth(),
            ) { Text(stringResource(R.string.deezer_lib_add_selected), maxLines = 1) }
            OutlinedButton(
                onClick = {
                    val target = selectedPlaylistId
                    val ids = selectedTrackIds()
                    if (target.isEmpty() || ids.isEmpty()) return@OutlinedButton
                    runBusy {
                        core.deezerRemoveFromPlaylist(target, ids).fold(
                            onSuccess = { onMessage(context.getString(R.string.deezer_lib_removed_count, ids.size)) },
                            onFailure = { report(it.message ?: context.getString(R.string.deezer_lib_need_login)) },
                        )
                    }
                },
                enabled = !busy && selectedPlaylistId.isNotEmpty() && selectedIds.isNotEmpty(),
                modifier = Modifier.fillMaxWidth(),
            ) { Text(stringResource(R.string.deezer_lib_remove_selected), maxLines = 1) }
        }

        // Create a Deezer playlist (optionally with the selected tracks)
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            OutlinedTextField(
                value = newPlaylistTitle,
                onValueChange = { newPlaylistTitle = it },
                label = { Text(stringResource(R.string.deezer_lib_create_label)) },
                singleLine = true,
                enabled = !busy,
                modifier = Modifier.weight(1f),
            )
            OutlinedButton(
                onClick = {
                    val title = newPlaylistTitle.trim()
                    if (title.isEmpty()) return@OutlinedButton
                    val ids = selectedTrackIds()
                    runBusy {
                        core.deezerCreatePlaylist(title, ids).fold(
                            onSuccess = { newId ->
                                newPlaylistTitle = ""
                                onMessage(context.getString(R.string.deezer_lib_created, newId))
                            },
                            onFailure = { report(it.message ?: context.getString(R.string.deezer_lib_need_login)) },
                        )
                    }
                },
                enabled = !busy && newPlaylistTitle.isNotBlank(),
            ) { Text(stringResource(R.string.deezer_lib_create), maxLines = 1) }
        }

        if (favorites.isNotEmpty()) {
            HorizontalDivider()
            favorites.forEachIndexed { index, track ->
                val deezerId = remoteHintId(track, "deezer")
                val artists =
                    track.artists.joinToString(", ").ifBlank {
                        stringResource(R.string.unknown_artist)
                    }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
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
                        onClick = { playTrackQueueOn(controller, context, favorites, index) },
                        enabled = controller != null,
                    ) { Text(stringResource(R.string.common_play), maxLines = 1) }
                    TextButton(
                        onClick = {
                            val id = deezerId ?: return@TextButton
                            runBusy {
                                core.deezerSetFavorite(id, liked = false).fold(
                                    onSuccess = { onMessage(context.getString(R.string.deezer_lib_favorite_set)) },
                                    onFailure = {
                                        report(
                                            it.message ?: context.getString(R.string.deezer_lib_need_login),
                                        )
                                    },
                                )
                            }
                        },
                        enabled = !busy && deezerId != null,
                    ) { Text(stringResource(R.string.deezer_lib_unset_favorite), maxLines = 1) }
                }
            }
        }
        errorText?.let { ScreenErrorText(it) }
    }
}
