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
 * External service playlist import: detects Spotify / Apple Music / Deezer / Tidal / Amazon
 * Music links without network I/O, imports the playlist into a local playlist without duplicate
 * tracks and lets the user play the imported result.
 */
@Composable
internal fun ServicePlaylistImportSection(
    core: OmniCore,
    controller: MediaController?,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val db = remember { OmniDatabase.get(context) }

    var input by rememberSaveable { mutableStateOf("") }
    var localName by rememberSaveable { mutableStateOf("") }
    var detected by remember { mutableStateOf<DetectedServiceLink?>(null) }
    var imported by remember { mutableStateOf<ServicePlaylistImportData?>(null) }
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
                report(t.message ?: context.getString(R.string.service_import_unsupported))
            } finally {
                busy = false
            }
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        HorizontalDivider()
        Text(
            stringResource(R.string.service_import_title),
            style = MaterialTheme.typography.titleMedium,
        )
        OutlinedTextField(
            value = input,
            onValueChange = { input = it },
            label = { Text(stringResource(R.string.service_import_input_label)) },
            singleLine = true,
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = localName,
            onValueChange = { localName = it },
            label = { Text(stringResource(R.string.service_import_name_label)) },
            singleLine = true,
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(
                onClick = {
                    val link = input.trim()
                    if (link.isEmpty()) {
                        report(context.getString(R.string.service_import_need_input))
                        return@OutlinedButton
                    }
                    runBusy {
                        core.detectServiceLinkJson(link).fold(
                            onSuccess = { raw ->
                                val linkInfo = parseDetectedServiceLink(raw)
                                detected = linkInfo
                                if (linkInfo == null) {
                                    report(context.getString(R.string.service_import_unsupported))
                                } else {
                                    onMessage(
                                        context.getString(
                                            R.string.service_import_detected,
                                            serviceDisplayName(linkInfo.service),
                                            linkInfo.kind,
                                        ),
                                    )
                                }
                            },
                            onFailure = {
                                report(it.message ?: context.getString(R.string.service_import_unsupported))
                            },
                        )
                    }
                },
                enabled = !busy && input.isNotBlank(),
                modifier = Modifier.weight(1f),
            ) { Text(stringResource(R.string.service_import_detect), maxLines = 1) }
            OutlinedButton(
                onClick = {
                    val link = input.trim()
                    if (link.isEmpty()) {
                        report(context.getString(R.string.service_import_need_input))
                        return@OutlinedButton
                    }
                    runBusy {
                        core.importServicePlaylistJson(link, 500u).fold(
                            onSuccess = { raw ->
                                val parsed = parseServicePlaylistImport(raw)
                                if (parsed == null) {
                                    report(context.getString(R.string.service_import_unsupported))
                                } else if (parsed.tracks.isEmpty()) {
                                    imported = parsed
                                    report(context.getString(R.string.service_import_empty))
                                } else {
                                    imported = parsed
                                    val playlistName =
                                        localName.trim().ifEmpty {
                                            "${serviceDisplayName(parsed.service)}: ${parsed.name}"
                                        }
                                    val result =
                                        saveTracksToLocalPlaylist(
                                            db = db,
                                            name = playlistName,
                                            description = parsed.description ?: parsed.owner,
                                            tracks = parsed.tracks,
                                        )
                                    onMessage(
                                        context.getString(
                                            R.string.service_import_done,
                                            playlistName,
                                            result.added,
                                            result.total,
                                        ),
                                    )
                                }
                            },
                            onFailure = {
                                report(it.message ?: context.getString(R.string.service_import_unsupported))
                            },
                        )
                    }
                },
                enabled = !busy && input.isNotBlank(),
                modifier = Modifier.weight(1f),
            ) {
                Text(
                    stringResource(
                        if (busy) R.string.accounts_busy else R.string.service_import_action,
                    ),
                    maxLines = 1,
                )
            }
        }
        if (busy) {
            CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
        }
        detected?.let { link ->
            Text(
                text =
                    stringResource(
                        R.string.service_import_detected,
                        serviceDisplayName(link.service),
                        link.kind,
                    ),
                style = MaterialTheme.typography.bodySmall,
            )
        }
        imported?.let { data ->
            Text(
                text = "${serviceDisplayName(data.service)}: ${data.name}",
                style = MaterialTheme.typography.titleSmall,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            val tracks = data.tracks
            tracks.take(50).forEachIndexed { index, track ->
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
        errorText?.let { ScreenErrorText(it) }
    }
}

/**
 * YouTube channel RSS: fetches the latest uploads of a channel (`@handle`, URL or `UC…` id) and
 * exposes Play / Add to queue / Save as playlist actions.
 */
@Composable
internal fun YoutubeRssSection(
    core: OmniCore,
    controller: MediaController?,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val db = remember { OmniDatabase.get(context) }

    var input by rememberSaveable { mutableStateOf("") }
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
            stringResource(R.string.youtube_rss_title),
            style = MaterialTheme.typography.titleMedium,
        )
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            OutlinedTextField(
                value = input,
                onValueChange = { input = it },
                label = { Text(stringResource(R.string.youtube_rss_input_label)) },
                singleLine = true,
                enabled = !busy,
                modifier = Modifier.weight(1f),
            )
            OutlinedButton(
                onClick = {
                    val query = input.trim()
                    if (query.isEmpty()) {
                        report(context.getString(R.string.youtube_rss_need_input))
                        return@OutlinedButton
                    }
                    if (busy) return@OutlinedButton
                    busy = true
                    errorText = null
                    scope.launch {
                        try {
                            core.youtubeRssFetchJson(query, 25u).fold(
                                onSuccess = { raw ->
                                    val parsed = parseNativeTracksJson(raw)
                                    tracks = parsed
                                    if (parsed.isEmpty()) {
                                        report(context.getString(R.string.youtube_rss_empty))
                                    } else {
                                        onMessage(context.getString(R.string.youtube_rss_done, parsed.size))
                                    }
                                },
                                onFailure = {
                                    report(it.message ?: context.getString(R.string.youtube_rss_empty))
                                },
                            )
                        } catch (e: CancellationException) {
                            throw e
                        } finally {
                            busy = false
                        }
                    }
                },
                enabled = !busy && input.isNotBlank(),
            ) {
                Text(
                    stringResource(
                        if (busy) R.string.accounts_busy else R.string.youtube_rss_fetch,
                    ),
                    maxLines = 1,
                )
            }
        }
        if (tracks.isNotEmpty()) {
            OutlinedButton(
                onClick = {
                    if (busy) return@OutlinedButton
                    val name = context.getString(R.string.youtube_rss_playlist_name, input.trim())
                    busy = true
                    errorText = null
                    scope.launch {
                        try {
                            val result = saveTracksToLocalPlaylist(db, name, null, tracks)
                            onMessage(
                                context.getString(R.string.playlist_saved_count, name, result.added),
                            )
                        } catch (e: CancellationException) {
                            throw e
                        } catch (t: Throwable) {
                            report(t.message ?: context.getString(R.string.youtube_rss_empty))
                        } finally {
                            busy = false
                        }
                    }
                },
                enabled = !busy,
                modifier = Modifier.fillMaxWidth(),
            ) { Text(stringResource(R.string.youtube_rss_save_playlist), maxLines = 1) }
        }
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
                TextButton(
                    onClick = {
                        if (enqueueTracksOn(controller, context, listOf(track)) > 0) {
                            onMessage(context.getString(R.string.common_queue))
                        }
                    },
                    enabled = controller != null,
                ) { Text(stringResource(R.string.common_queue), maxLines = 1) }
            }
        }
        errorText?.let { ScreenErrorText(it) }
    }
}
