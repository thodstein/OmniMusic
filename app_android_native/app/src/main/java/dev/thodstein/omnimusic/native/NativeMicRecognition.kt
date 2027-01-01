@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package dev.thodstein.omnimusic.native

import android.Manifest
import android.annotation.SuppressLint
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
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
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.media3.session.MediaController
import dev.thodstein.omnimusic.nativeclient.R
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream

/**
 * Captures mono 16-bit PCM from the microphone into a little-endian byte buffer bounded by
 * [maxSeconds]. All blocking `AudioRecord` calls run off the main thread; [release] frees the
 * microphone immediately.
 */
internal class MicCaptureSession(
    val sampleRate: Int = OmniCore.MIC_SAMPLE_RATE.toInt(),
    maxSeconds: Int = OmniCore.MIC_MAX_SECONDS,
) {
    private val output = ByteArrayOutputStream()
    private var record: AudioRecord? = null

    @Volatile
    private var stopped = false

    val maxBytes: Int = micMaxBytes(sampleRate, maxSeconds)

    /** Opens and starts the microphone; returns `false` when the recorder cannot be initialized. */
    @SuppressLint("MissingPermission")
    fun start(): Boolean {
        if (record != null) return true
        val minBuffer =
            AudioRecord.getMinBufferSize(
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
        if (minBuffer <= 0) return false
        val bufferBytes = maxOf(minBuffer, sampleRate * 2 / 5)
        val created =
            try {
                AudioRecord(
                    MediaRecorder.AudioSource.MIC,
                    sampleRate,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    bufferBytes,
                )
            } catch (_: SecurityException) {
                return false
            } catch (_: IllegalArgumentException) {
                return false
            }
        if (created.state != AudioRecord.STATE_INITIALIZED) {
            created.release()
            return false
        }
        return try {
            created.startRecording()
            if (created.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                created.release()
                false
            } else {
                record = created
                true
            }
        } catch (_: SecurityException) {
            created.release()
            false
        } catch (_: IllegalStateException) {
            created.release()
            false
        }
    }

    /**
     * Reads the next PCM chunk (blocking). Returns the number of appended bytes, `0` when no
     * samples were available, or `-1` when recording should stop (stop requested or budget
     * reached).
     */
    fun captureChunk(): Int {
        val recorder = record ?: return -1
        if (stopped) return -1
        if (output.size() >= maxBytes) return -1
        val shorts = ShortArray(CHUNK_SAMPLES)
        val read =
            try {
                recorder.read(shorts, 0, shorts.size)
            } catch (_: IllegalStateException) {
                return -1
            }
        if (read <= 0) return 0
        val remainingSamples = (maxBytes - output.size()) / 2
        val limit = minOf(read, remainingSamples)
        if (limit <= 0) return -1
        val bytes = ByteArray(limit * 2)
        for (index in 0 until limit) {
            val value = shorts[index].toInt()
            bytes[index * 2] = (value and 0xFF).toByte()
            bytes[index * 2 + 1] = ((value shr 8) and 0xFF).toByte()
        }
        output.write(bytes, 0, bytes.size)
        return bytes.size
    }

    fun recordedBytes(): Int = output.size()

    fun bytes(): ByteArray = output.toByteArray()

    /** Asks the capture loop to stop; the already recorded audio stays available in [bytes]. */
    fun requestStop() {
        stopped = true
    }

    /** Stops and releases the microphone; safe to call multiple times. */
    fun release() {
        stopped = true
        val recorder = record
        record = null
        if (recorder != null) {
            runCatching { recorder.stop() }
            runCatching { recorder.release() }
        }
    }

    private companion object {
        const val CHUNK_SAMPLES = 2048
    }
}

/**
 * Microphone recognition: records up to 10 seconds of mono 16-bit PCM at 44.1 kHz, computes the
 * Chromaprint fingerprint in the Rust core (`micFingerprintPcm`), looks it up on AcoustID with
 * the same application key as the rest of the app and lets the user search + play the match.
 * The microphone is always released on dispose.
 */
@Composable
internal fun MicRecognitionSection(
    core: OmniCore,
    controller: MediaController?,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val sampleRate = OmniCore.MIC_SAMPLE_RATE.toInt()

    var state by remember { mutableStateOf(MicRecognizeState()) }
    var searching by remember { mutableStateOf(false) }
    var captureJob by remember { mutableStateOf<Job?>(null) }
    var session by remember { mutableStateOf<MicCaptureSession?>(null) }
    var permissionGranted by remember { mutableStateOf(false) }

    val permissionLauncher =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            if (granted) {
                permissionGranted = true
            } else {
                state =
                    MicRecognizeState(
                        phase = MicRecognizePhase.ERROR,
                        message = context.getString(R.string.mic_permission_denied),
                    )
            }
        }

    suspend fun processCapture(captured: MicCaptureSession) {
        state = MicRecognizeState(phase = MicRecognizePhase.PROCESSING)
        val pcm = captured.bytes()
        captured.release()
        if (session === captured) session = null
        if (micRecordedSeconds(pcm.size, sampleRate) < 1.0) {
            state =
                MicRecognizeState(
                    phase = MicRecognizePhase.ERROR,
                    message = context.getString(R.string.mic_too_short),
                )
            return
        }
        val fingerprintRaw = core.micFingerprintPcm(pcm, OmniCore.MIC_SAMPLE_RATE)
        val fingerprint = fingerprintRaw.getOrNull()?.let { parseMicFingerprint(it) }
        if (fingerprintRaw.isFailure || fingerprint == null) {
            val detail =
                fingerprintRaw.exceptionOrNull()?.message
                    ?: context.getString(R.string.mic_error_fmt, "fingerprint")
            state = MicRecognizeState(phase = MicRecognizePhase.ERROR, message = detail)
            return
        }
        val lookup =
            core.acoustidLookupJson(
                fingerprint = fingerprint.fingerprint,
                durationS = fingerprint.durationS.toUInt(),
                clientKey = TrackerSecrets.acoustidKey(context),
            )
        val matches = lookup.getOrNull()?.let { parseAcoustidMatches(it) }
        if (lookup.isFailure || matches == null) {
            val detail =
                lookup.exceptionOrNull()?.message
                    ?: context.getString(R.string.mic_error_fmt, "AcoustID")
            state = MicRecognizeState(phase = MicRecognizePhase.ERROR, message = detail)
            return
        }
        val best = bestAcoustidMatch(matches)
        state = MicRecognizeState(phase = MicRecognizePhase.RESULT, match = best)
        if (best == null) onMessage(context.getString(R.string.mic_no_match))
    }

    fun startRecording() {
        if (state.isBusy) return
        val created = MicCaptureSession(sampleRate, OmniCore.MIC_MAX_SECONDS)
        if (!created.start()) {
            created.release()
            state =
                MicRecognizeState(
                    phase = MicRecognizePhase.ERROR,
                    message = context.getString(R.string.mic_error_fmt, "AudioRecord"),
                )
            return
        }
        session = created
        state =
            MicRecognizeState(
                phase = MicRecognizePhase.RECORDING,
                remainingSeconds = OmniCore.MIC_MAX_SECONDS,
                progress = 0f,
            )
        captureJob =
            scope.launch {
                var finished = false
                while (!finished) {
                    val read = withContext(Dispatchers.IO) { created.captureChunk() }
                    if (read < 0) {
                        finished = true
                    } else {
                        val next =
                            micRecordingState(
                                recordedBytes = created.recordedBytes(),
                                sampleRate = sampleRate,
                                maxSeconds = OmniCore.MIC_MAX_SECONDS,
                            )
                        state = next
                        if (next.phase == MicRecognizePhase.PROCESSING) finished = true
                        if (read == 0) delay(20)
                    }
                }
                processCapture(created)
            }
    }

    LaunchedEffect(permissionGranted) {
        if (permissionGranted) {
            permissionGranted = false
            startRecording()
        }
    }

    DisposableEffect(Unit) {
        onDispose {
            captureJob?.cancel()
            captureJob = null
            session?.release()
            session = null
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        HorizontalDivider()
        Text(
            stringResource(R.string.mic_title),
            style = MaterialTheme.typography.titleMedium,
        )
        Text(
            stringResource(R.string.mic_hint),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (state.isRecording) {
                Button(
                    onClick = {
                        session?.requestStop()
                        if (state.phase == MicRecognizePhase.RECORDING) {
                            state = state.copy(phase = MicRecognizePhase.PROCESSING)
                        }
                    },
                    modifier = Modifier.weight(1f),
                ) { Text(stringResource(R.string.mic_stop), maxLines = 1) }
            } else {
                OutlinedButton(
                    onClick = {
                        when {
                            state.phase == MicRecognizePhase.PROCESSING || searching -> Unit
                            ContextCompat.checkSelfPermission(
                                context,
                                Manifest.permission.RECORD_AUDIO,
                            ) == PackageManager.PERMISSION_GRANTED -> startRecording()
                            else -> permissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
                        }
                    },
                    enabled = !state.isBusy && !searching,
                    modifier = Modifier.weight(1f),
                ) { Text(stringResource(R.string.mic_start), maxLines = 1) }
            }
            if (state.isBusy || searching) {
                CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
            }
        }
        when (state.phase) {
            MicRecognizePhase.RECORDING -> {
                Text(
                    stringResource(R.string.mic_recording, state.remainingSeconds),
                    style = MaterialTheme.typography.bodySmall,
                )
                LinearProgressIndicator(
                    progress = { state.progress },
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            MicRecognizePhase.PROCESSING -> {
                Text(
                    stringResource(if (searching) R.string.mic_searching else R.string.mic_processing),
                    style = MaterialTheme.typography.bodySmall,
                )
            }
            MicRecognizePhase.RESULT -> {
                val match = state.match
                if (match == null) {
                    Text(
                        stringResource(R.string.mic_no_match),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                } else {
                    Text(
                        stringResource(R.string.mic_match_found, match.label),
                        style = MaterialTheme.typography.bodyMedium,
                    )
                    Text(
                        stringResource(R.string.mic_match_score, match.scorePercent),
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    match.release?.takeIf { it.isNotBlank() }?.let { release ->
                        Text(
                            text = release,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    OutlinedButton(
                        onClick = {
                            if (searching) return@OutlinedButton
                            searching = true
                            val query =
                                listOf(match.title, match.artists.joinToString(" "))
                                    .filter { it.isNotBlank() }
                                    .joinToString(" ")
                            scope.launch {
                                try {
                                    core.searchCatalog(query, 10u).fold(
                                        onSuccess = { result ->
                                            if (result.tracks.isEmpty()) {
                                                onMessage(context.getString(R.string.mic_search_empty))
                                            } else if (!playTrackQueueOn(controller, context, result.tracks, 0)) {
                                                onMessage(context.getString(R.string.player_not_connected))
                                            }
                                        },
                                        onFailure = {
                                            onMessage(
                                                it.message ?: context.getString(R.string.mic_search_empty),
                                            )
                                        },
                                    )
                                } catch (e: CancellationException) {
                                    throw e
                                } finally {
                                    searching = false
                                }
                            }
                        },
                        enabled = !searching && controller != null,
                        modifier = Modifier.fillMaxWidth(),
                    ) { Text(stringResource(R.string.mic_play_found), maxLines = 1) }
                }
            }
            else -> Unit
        }
        state.message?.takeIf { it.isNotBlank() }?.let { ScreenErrorText(it) }
    }
}
