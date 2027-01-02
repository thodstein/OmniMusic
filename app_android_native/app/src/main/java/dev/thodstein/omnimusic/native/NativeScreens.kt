@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package dev.thodstein.omnimusic.native

import android.content.ClipData
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import dev.thodstein.omnimusic.core.NativeTrack
import dev.thodstein.omnimusic.nativeclient.R
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.Locale

internal const val SECRET_SYNC_SERVER = "sync.serverUrl"
internal const val SECRET_SYNC_USER = "sync.username"
internal const val SECRET_SYNC_PASSWORD = "sync.password"
internal const val SECRET_SYNC_SESSION = "sync.session"
internal const val SECRET_SYNC_TLS_MODE = "sync.tlsMode"
internal const val SECRET_SYNC_TLS_PIN = "sync.tlsPin"
internal const val SECRET_LAN_SERVER_PAIRING = "lan.serverPairing"
internal const val SECRET_LAN_SERVER_ADDR = "lan.serverAddr"
internal const val SECRET_LAN_CLIENT_ADDR = "lan.clientAddr"
internal const val SECRET_LAN_CLIENT_PAIRING = "lan.clientPairing"
internal const val SECRET_SUBSONIC_BASE = "subsonic.baseUrl"
internal const val SECRET_SUBSONIC_USER = "subsonic.username"
internal const val SECRET_SUBSONIC_PASSWORD = "subsonic.password"

internal fun copyToClipboard(
    context: android.content.Context,
    label: String,
    text: String,
) {
    val manager =
        context.applicationContext.getSystemService(android.content.ClipboardManager::class.java)
            ?: return
    manager.setPrimaryClip(ClipData.newPlainText(label, text))
}

internal suspend fun performCatalogDownload(
    context: android.content.Context,
    core: OmniCore,
    title: String,
    artists: List<String>,
    album: String?,
    durationMs: ULong,
    youtubeId: String?,
    format: String,
    sourceHints: Map<String, String> = emptyMap(),
): Result<String> {
    val appContext = context.applicationContext
    val db = OmniDatabase.get(appContext)
    val downloadId =
        withContext(Dispatchers.IO) {
            db.insertDownload(
                trackId = youtubeId?.takeIf { it.isNotBlank() }?.let { MediaIds.ytmTrack(it) },
                title = title,
                artists = artists,
                format = format,
            )
        }
    withContext(Dispatchers.IO) { db.updateDownload(downloadId, status = "downloading") }
    val outputDir =
        File(appContext.getExternalFilesDir(null) ?: appContext.filesDir, "downloads")
            .apply { mkdirs() }
            .absolutePath
    val result =
        core.downloadCatalogTrack(
            title = title,
            artists = artists,
            album = album,
            durationMs = durationMs,
            youtubeId = youtubeId,
            outputDirectory = outputDir,
            format = format,
            sourceHints = sourceHints,
        )
    withContext(Dispatchers.IO) {
        result.fold(
            onSuccess = { raw ->
                val outcome = parseDownloadOutcome(raw)
                db.updateDownload(
                    downloadId,
                    status = "done",
                    progressBytes = outcome?.bytes ?: 0L,
                    totalBytes = outcome?.bytes ?: 0L,
                    outputPath = outcome?.outputPath ?: raw.trim(),
                )
            },
            onFailure = { error ->
                db.updateDownload(downloadId, status = "failed", error = error.message ?: "download failed")
            },
        )
    }
    return result
}

internal fun importedToNativeTrack(track: ImportedTrack): NativeTrack {
    val hints = LinkedHashMap<String, String>()
    hints.putAll(track.sourceHints)
    track.youtubeId
        ?.trim()
        ?.takeIf { it.isNotEmpty() && !it.contains("://") }
        ?.let { hints["youtube"] = it }
    return NativeTrack(
        id = track.id ?: track.title,
        title = track.title,
        artists = track.artists,
        album = track.album,
        durationMs = track.durationMs.coerceAtLeast(0L).toULong(),
        isrc = track.isrc,
        isExplicit = track.isExplicit,
        coverUrl = null,
        localPath = track.localPath,
        youtubeId = track.youtubeId,
        cueStartMs = null,
        cueEndMs = null,
        sourceHints = hints,
    )
}

// ---------------------------------------------------------------------------------------------
// DSP tab
// ---------------------------------------------------------------------------------------------

@Composable
internal fun DspTab(
    core: OmniCore,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var settings by remember { mutableStateOf(EqDefaults.flat()) }
    var defaultConfig by remember { mutableStateOf("{}") }
    var filterPreview by remember { mutableStateOf<String?>(null) }
    var loading by remember { mutableStateOf(true) }
    var selectedPreset by remember { mutableStateOf("flat") }

    LaunchedEffect(Unit) {
        val default = core.dspDefaultConfigJson().getOrNull() ?: "{}"
        defaultConfig = default
        val stored = PlaybackService.storedDspConfig(context)
        settings = EqDefaults.parseConfig(stored ?: default)
        selectedPreset =
            EqDefaults.presets
                .firstOrNull { preset ->
                    preset.bandsDb.zip(settings.bandsDb).all { (a, b) -> kotlin.math.abs(a - b) < 0.05f }
                }?.id ?: "custom"
        loading = false
    }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        item(key = "dsp-header") {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text("Эквалайзер и усиление", style = MaterialTheme.typography.titleMedium)
                Text(
                    "10 полос (31 Гц – 16 кГц) через системный AudioEffect на аудиосессии ExoPlayer. " +
                        "Конфиг хранится в SQLite и объединяется с dsp_default_config_json ядра.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                if (loading) {
                    CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                }
            }
        }
        item(key = "dsp-presets") {
            Row(
                modifier = Modifier.horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                EqDefaults.presets.forEach { preset ->
                    val active = preset.id == selectedPreset
                    if (active) {
                        Button(onClick = {}) { Text(preset.name) }
                    } else {
                        OutlinedButton(
                            onClick = {
                                selectedPreset = preset.id
                                settings = settings.copy(bandsDb = preset.bandsDb)
                            },
                        ) { Text(preset.name) }
                    }
                }
            }
        }
        itemsIndexed(EqDefaults.bandFreqsHz) { index, freq ->
            val gain = settings.bandsDb.getOrElse(index) { 0f }
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                val label =
                    if (freq >= 1000f) {
                        String.format(Locale.US, "%.0fк", freq / 1000f)
                    } else {
                        String.format(Locale.US, "%.0f", freq)
                    }
                Text(
                    text = label,
                    style = MaterialTheme.typography.labelMedium,
                    modifier = Modifier.width(44.dp),
                )
                Slider(
                    value = gain,
                    onValueChange = { value ->
                        selectedPreset = "custom"
                        val bands = settings.bandsDb.toMutableList()
                        while (bands.size < EqDefaults.BAND_COUNT) bands.add(0f)
                        bands[index] = value.coerceIn(EqDefaults.MIN_GAIN_DB, EqDefaults.MAX_GAIN_DB)
                        settings = settings.copy(bandsDb = bands)
                    },
                    valueRange = EqDefaults.MIN_GAIN_DB..EqDefaults.MAX_GAIN_DB,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    text = String.format(Locale.US, "%+.1f дБ", gain),
                    style = MaterialTheme.typography.labelSmall,
                    modifier = Modifier.width(64.dp),
                )
            }
        }
        item(key = "dsp-preamp") {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(
                    text = String.format(Locale.US, "Предусиление: %+.1f дБ (LoudnessEnhancer)", settings.preampDb),
                    style = MaterialTheme.typography.labelLarge,
                )
                Slider(
                    value = settings.preampDb,
                    onValueChange = { value ->
                        settings = settings.copy(preampDb = value.coerceIn(-12f, 12f))
                    },
                    valueRange = -12f..12f,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
        item(key = "dsp-apply") {
            Button(
                onClick = {
                    val fullConfig = EqDefaults.mergeIntoDspConfig(defaultConfig, settings)
                    if (!EqDefaults.isActive(settings)) {
                        PlaybackService.applyDspConfig(context, fullConfig)
                        filterPreview = null
                        onMessage("Эквалайзер выключен (Flat)")
                    } else {
                        scope.launch {
                            val preview = core.buildDspFilter(fullConfig).getOrNull()
                            PlaybackService.applyDspConfig(context, fullConfig)
                            filterPreview = preview
                            onMessage("DSP применён")
                        }
                    }
                },
                modifier = Modifier.fillMaxWidth(),
            ) { Text("Применить к воспроизведению") }
        }
        if (filterPreview != null) {
            item(key = "dsp-filter-preview") {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text("MPV-фильтр ядра:", style = MaterialTheme.typography.labelMedium)
                    Text(
                        text = filterPreview!!.ifBlank { "(пусто — flat)" },
                        style = MaterialTheme.typography.bodySmall,
                        fontFamily = FontFamily.Monospace,
                    )
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Downloads / storage / audit / ringtone tab
// ---------------------------------------------------------------------------------------------

@Composable
internal fun DownloadsTab(
    core: OmniCore,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val db = remember { OmniDatabase.get(context) }

    var title by rememberSaveable { mutableStateOf("") }
    var artists by rememberSaveable { mutableStateOf("") }
    var album by rememberSaveable { mutableStateOf("") }
    var durationText by rememberSaveable { mutableStateOf("") }
    var format by rememberSaveable { mutableStateOf("auto") }
    var downloading by remember { mutableStateOf(false) }
    var downloads by remember { mutableStateOf<List<DownloadRecord>>(emptyList()) }

    var storageReport by remember { mutableStateOf<StorageReportData?>(null) }
    var storageBusy by remember { mutableStateOf(false) }
    var lastPruned by remember { mutableStateOf<Int?>(null) }

    var flacPath by rememberSaveable { mutableStateOf("") }
    var flacOutDir by rememberSaveable { mutableStateOf("") }
    var compressResult by remember { mutableStateOf<String?>(null) }

    var audit by remember { mutableStateOf<AuditReportData?>(null) }
    var auditError by remember { mutableStateOf<String?>(null) }

    var ringtoneSource by rememberSaveable { mutableStateOf("") }
    var ringtoneOut by rememberSaveable { mutableStateOf("") }
    var ringtoneStart by rememberSaveable { mutableStateOf("0") }
    var ringtoneEnd by rememberSaveable { mutableStateOf("30000") }
    var ringtoneFadeIn by rememberSaveable { mutableStateOf("500") }
    var ringtoneFadeOut by rememberSaveable { mutableStateOf("1000") }
    var ringtonePeaks by remember { mutableStateOf<List<Float>>(emptyList()) }
    var ringtoneBytes by remember { mutableStateOf<Long?>(null) }

    fun refreshDownloads() {
        downloads = runCatching { db.listDownloads(100) }.getOrDefault(emptyList())
    }

    fun scanStorage() {
        if (storageBusy) return
        storageBusy = true
        val root = File(context.filesDir, "storage").apply { mkdirs() }.absolutePath
        scope.launch {
            core.storageScan(root, 2uL * 1024uL * 1024uL * 1024uL).fold(
                onSuccess = { storageReport = parseStorageReport(it) },
                onFailure = { onMessage(it.message ?: "storage scan failed") },
            )
            storageBusy = false
        }
    }

    LaunchedEffect(Unit) {
        refreshDownloads()
        scanStorage()
    }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        item(key = "downloads-form") {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Загрузки", style = MaterialTheme.typography.titleMedium)
                OutlinedTextField(
                    value = title,
                    onValueChange = { title = it },
                    label = { Text("Название") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = artists,
                    onValueChange = { artists = it },
                    label = { Text("Исполнители (через запятую)") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = album,
                    onValueChange = { album = it },
                    label = { Text("Альбом (необязательно)") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = durationText,
                    onValueChange = { durationText = it.filter { ch -> ch.isDigit() } },
                    label = { Text("Длительность, сек (необязательно)") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    listOf("auto", "flac", "opus", "mp3").forEach { option ->
                        if (format == option) {
                            Button(onClick = {}) { Text(option) }
                        } else {
                            OutlinedButton(onClick = { format = option }) { Text(option) }
                        }
                    }
                }
                Button(
                    onClick = {
                        val cleanTitle = title.trim()
                        if (cleanTitle.isEmpty() || downloading) return@Button
                        downloading = true
                        val artistList = artists.split(",").map { it.trim() }.filter { it.isNotEmpty() }
                        val durationMs = (durationText.toLongOrNull() ?: 0L).coerceAtLeast(0L) * 1000L
                        scope.launch {
                            performCatalogDownload(
                                context = context,
                                core = core,
                                title = cleanTitle,
                                artists = artistList,
                                album = album.trim().takeIf { it.isNotEmpty() },
                                durationMs = durationMs.toULong(),
                                youtubeId = null,
                                format = format,
                            ).fold(
                                onSuccess = { raw ->
                                    val outcome = parseDownloadOutcome(raw)
                                    onMessage("Скачано: ${outcome?.outputPath ?: raw}")
                                },
                                onFailure = { onMessage(it.message ?: "download failed") },
                            )
                            refreshDownloads()
                            downloading = false
                        }
                    },
                    enabled = !downloading && title.isNotBlank(),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    if (downloading) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                            color = MaterialTheme.colorScheme.onPrimary,
                        )
                        Spacer(Modifier.width(8.dp))
                    }
                    Text(if (downloading) "Загрузка…" else "Скачать")
                }
            }
        }
        item(key = "downloads-list-header") {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Очередь / история (${downloads.size})", style = MaterialTheme.typography.titleSmall)
                Spacer(Modifier.width(8.dp))
                TextButton(onClick = { refreshDownloads() }) { Text("Обновить") }
            }
        }
        if (downloads.isEmpty()) {
            item(key = "downloads-empty") {
                Text(
                    "Записей о загрузках пока нет",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        items(downloads, key = { it.id }) { record ->
            Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant)) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(record.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(
                            "${record.artists.joinToString(", ")} · ${record.format} · ${record.status}" +
                                (record.outputPath?.let { " · $it" } ?: ""),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                        record.error?.takeIf { it.isNotBlank() }?.let {
                            Text(
                                it,
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.error,
                            )
                        }
                    }
                    TextButton(
                        onClick = {
                            db.deleteDownload(record.id)
                            refreshDownloads()
                        },
                    ) { Text("Удалить") }
                }
            }
        }
        item(key = "storage-tools") {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                HorizontalDivider()
                Text("Хранилище и обслуживание", style = MaterialTheme.typography.titleMedium)
                val report = storageReport
                if (report != null) {
                    Text(
                        "Кэш ${formatBytes(report.cacheBytes)} · Загрузки ${formatBytes(report.downloadsBytes)} · " +
                            "Записи ${formatBytes(
                                report.recordingsBytes,
                            )} · Обложки ${formatBytes(report.coversBytes)} · " +
                            "БД ${formatBytes(report.dbBytes)} · файлов ${report.entryCount}",
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
                lastPruned?.let { count ->
                    Text("LRU-очистка удалила файлов: $count", style = MaterialTheme.typography.bodySmall)
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(
                        onClick = { scanStorage() },
                        enabled = !storageBusy,
                        modifier = Modifier.weight(1f),
                    ) { Text("Сканировать") }
                    OutlinedButton(
                        onClick = {
                            val root = File(context.filesDir, "storage").apply { mkdirs() }.absolutePath
                            scope.launch {
                                core.storagePruneLru(root, 2uL * 1024uL * 1024uL * 1024uL).fold(
                                    onSuccess = { removed ->
                                        lastPruned = removed.size
                                        onMessage("Удалено файлов: ${removed.size}")
                                    },
                                    onFailure = { onMessage(it.message ?: "prune failed") },
                                )
                                scanStorage()
                            }
                        },
                        enabled = !storageBusy,
                        modifier = Modifier.weight(1f),
                    ) { Text("Очистить LRU") }
                }
            }
        }
        item(key = "compress-flac") {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("FLAC → Opus", style = MaterialTheme.typography.titleSmall)
                OutlinedTextField(
                    value = flacPath,
                    onValueChange = { flacPath = it },
                    label = { Text("Путь к FLAC") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = flacOutDir,
                    onValueChange = { flacOutDir = it },
                    label = { Text("Папка результата") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedButton(
                    onClick = {
                        if (flacPath.isBlank() || flacOutDir.isBlank()) return@OutlinedButton
                        scope.launch {
                            core.storageCompressFlac(flacPath.trim(), flacOutDir.trim()).fold(
                                onSuccess = {
                                    compressResult = it
                                    onMessage("FLAC → Opus: $it")
                                },
                                onFailure = { onMessage(it.message ?: "compress failed") },
                            )
                        }
                    },
                    enabled = flacPath.isNotBlank() && flacOutDir.isNotBlank(),
                    modifier = Modifier.fillMaxWidth(),
                ) { Text("Сжать FLAC в Opus") }
                compressResult?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        item(key = "library-audit") {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("Аудит библиотеки", style = MaterialTheme.typography.titleSmall)
                OutlinedButton(
                    onClick = {
                        val scanned = LibraryStore.localTracks()
                        val tracks =
                            scanned.map { track ->
                                ImportedTrack(
                                    id = track.id,
                                    title = track.title,
                                    artists = track.artists,
                                    album = track.album,
                                    durationMs = track.durationMs.toLong(),
                                    isrc = track.isrc,
                                    youtubeId = track.youtubeId,
                                    localPath = track.localPath,
                                    isExplicit = track.isExplicit,
                                    sourceHints = track.sourceHints,
                                )
                            }
                        scope.launch {
                            val tracksJson = buildCanonicalTracksJson(tracks)
                            core.libraryAuditJson(tracksJson).fold(
                                onSuccess = {
                                    audit = parseAuditReport(it)
                                    auditError = null
                                },
                                onFailure = { auditError = it.message ?: "audit failed" },
                            )
                        }
                    },
                    modifier = Modifier.fillMaxWidth(),
                ) { Text("Проверить библиотеку (${LibraryStore.localTracks().size} треков)") }
                auditError?.let { ScreenErrorText(it) }
                audit?.let { report ->
                    Text(
                        "Треков: ${report.totalTracks} · дублей: ${report.duplicateGroups.size} · замечаний: ${report.issueLines.size}",
                        style = MaterialTheme.typography.bodySmall,
                    )
                    report.duplicateGroups.take(5).forEach {
                        Text(
                            "Дубль: $it",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    report.issueLines.take(5).forEach {
                        Text(
                            it,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }
        item(key = "ringtone") {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("Рингтон (WAV)", style = MaterialTheme.typography.titleSmall)
                OutlinedTextField(
                    value = ringtoneSource,
                    onValueChange = { ringtoneSource = it },
                    label = { Text("Исходный WAV") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = ringtoneOut,
                    onValueChange = { ringtoneOut = it },
                    label = { Text("Выходной WAV") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    NumberField("Старт мс", ringtoneStart, { ringtoneStart = it }, Modifier.weight(1f))
                    NumberField("Конец мс", ringtoneEnd, { ringtoneEnd = it }, Modifier.weight(1f))
                }
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    NumberField("Fade in", ringtoneFadeIn, { ringtoneFadeIn = it }, Modifier.weight(1f))
                    NumberField("Fade out", ringtoneFadeOut, { ringtoneFadeOut = it }, Modifier.weight(1f))
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(
                        onClick = {
                            if (ringtoneSource.isBlank()) return@OutlinedButton
                            scope.launch {
                                core.ringtoneWaveform(ringtoneSource.trim(), 64u).fold(
                                    onSuccess = { peaks ->
                                        ringtonePeaks = peaks
                                        onMessage("Waveform: ${peaks.size} точек")
                                    },
                                    onFailure = { onMessage(it.message ?: "waveform failed") },
                                )
                            }
                        },
                        enabled = ringtoneSource.isNotBlank(),
                        modifier = Modifier.weight(1f),
                    ) { Text("Waveform") }
                    Button(
                        onClick = {
                            if (ringtoneSource.isBlank() || ringtoneOut.isBlank()) return@Button
                            scope.launch {
                                core
                                    .ringtoneCutWav(
                                        sourcePath = ringtoneSource.trim(),
                                        outputPath = ringtoneOut.trim(),
                                        startMs = (ringtoneStart.toLongOrNull() ?: 0L).coerceAtLeast(0L).toULong(),
                                        endMs = (ringtoneEnd.toLongOrNull() ?: 0L).coerceAtLeast(0L).toULong(),
                                        fadeInMs = (ringtoneFadeIn.toLongOrNull() ?: 0L).coerceAtLeast(0L).toULong(),
                                        fadeOutMs = (ringtoneFadeOut.toLongOrNull() ?: 0L).coerceAtLeast(0L).toULong(),
                                    ).fold(
                                        onSuccess = { bytes ->
                                            ringtoneBytes = bytes.toLong()
                                            onMessage("Рингтон сохранён: $bytes байт")
                                        },
                                        onFailure = { onMessage(it.message ?: "ringtone cut failed") },
                                    )
                            }
                        },
                        enabled = ringtoneSource.isNotBlank() && ringtoneOut.isNotBlank(),
                        modifier = Modifier.weight(1f),
                    ) { Text("Нарезать") }
                }
                if (ringtonePeaks.isNotEmpty()) {
                    WaveformBars(ringtonePeaks)
                }
                ringtoneBytes?.let {
                    Text("Сохранено байт: $it", style = MaterialTheme.typography.bodySmall)
                }
            }
        }
    }
}

@Composable
private fun NumberField(
    label: String,
    value: String,
    onValueChange: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    OutlinedTextField(
        value = value,
        onValueChange = { onValueChange(it.filter { ch -> ch.isDigit() }) },
        label = { Text(label, maxLines = 1) },
        singleLine = true,
        modifier = modifier,
    )
}

@Composable
private fun WaveformBars(peaks: List<Float>) {
    Row(
        modifier =
            Modifier
                .fillMaxWidth()
                .height(48.dp)
                .padding(vertical = 4.dp),
        verticalAlignment = Alignment.Bottom,
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        peaks.take(64).forEach { peak ->
            val fraction = peak.coerceIn(0f, 1f)
            Box(
                modifier =
                    Modifier
                        .weight(1f)
                        .height((48f * fraction).coerceAtLeast(2f).dp)
                        .padding(0.dp),
            ) {
                Box(
                    modifier =
                        Modifier
                            .fillMaxSize()
                            .padding(0.dp),
                ) {
                    Card(
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.primary),
                        shape = RoundedCornerShape(2.dp),
                        modifier = Modifier.fillMaxSize(),
                    ) {}
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Sync tab
// ---------------------------------------------------------------------------------------------

@Composable
internal fun SyncTab(
    core: OmniCore,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val db = remember { OmniDatabase.get(context) }

    var serverUrl by rememberSaveable { mutableStateOf("") }
    var username by rememberSaveable { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var sessionJson by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var statusText by remember { mutableStateOf<String?>(null) }

    var tlsMode by remember { mutableStateOf(SyncTlsMode.SYSTEM) }
    var tlsPin by remember { mutableStateOf("") }
    var tlsProbeText by remember { mutableStateOf<String?>(null) }
    var tlsBusy by remember { mutableStateOf(false) }

    var backupPassword by remember { mutableStateOf("") }
    var backupPlain by remember { mutableStateOf("") }
    var backupEnvelope by remember { mutableStateOf("") }

    var lanServerEnabled by rememberSaveable { mutableStateOf(true) }
    var lanUseTls by rememberSaveable { mutableStateOf(false) }
    var lanServerBusy by remember { mutableStateOf(false) }
    var lanRunning by remember { mutableStateOf(false) }
    var lanPort by rememberSaveable { mutableStateOf(LAN_DEFAULT_PORT.toString()) }
    var lanAddr by remember { mutableStateOf("") }
    var lanPairing by remember { mutableStateOf<String?>(null) }
    var lanServerPairingStored by remember { mutableStateOf<String?>(null) }
    var lanServerStatus by remember { mutableStateOf<String?>(null) }
    var lanClientAddr by remember { mutableStateOf("") }
    var lanClientPairing by remember { mutableStateOf("") }
    var lanClientBusy by remember { mutableStateOf(false) }
    var lanPingText by remember { mutableStateOf<String?>(null) }
    var lanRemoteStateText by remember { mutableStateOf<String?>(null) }
    var lanSendResultText by remember { mutableStateOf<String?>(null) }
    var peers by remember { mutableStateOf<List<String>>(emptyList()) }
    var lanBusy by remember { mutableStateOf(false) }

    var stateLoaded by remember { mutableStateOf(false) }

    fun persistTls() {
        SecureSecretStore.put(context, SECRET_SYNC_TLS_MODE, SyncTlsMode.normalize(tlsMode))
        val cleanPin = tlsPin.trim()
        if (cleanPin.isEmpty()) {
            SecureSecretStore.remove(context, SECRET_SYNC_TLS_PIN)
        } else {
            SecureSecretStore.put(context, SECRET_SYNC_TLS_PIN, cleanPin)
        }
    }

    LaunchedEffect(Unit) {
        serverUrl = SecureSecretStore.get(context, SECRET_SYNC_SERVER).orEmpty()
        username = SecureSecretStore.get(context, SECRET_SYNC_USER).orEmpty()
        password = SecureSecretStore.get(context, SECRET_SYNC_PASSWORD).orEmpty()
        sessionJson = SecureSecretStore.get(context, SECRET_SYNC_SESSION)
        tlsMode = SyncTlsMode.normalize(SecureSecretStore.get(context, SECRET_SYNC_TLS_MODE))
        tlsPin = SecureSecretStore.get(context, SECRET_SYNC_TLS_PIN).orEmpty()
        lanServerPairingStored = SecureSecretStore.get(context, SECRET_LAN_SERVER_PAIRING)
        lanAddr = SecureSecretStore.get(context, SECRET_LAN_SERVER_ADDR).orEmpty()
        lanClientAddr = SecureSecretStore.get(context, SECRET_LAN_CLIENT_ADDR).orEmpty()
        lanClientPairing = SecureSecretStore.get(context, SECRET_LAN_CLIENT_PAIRING).orEmpty()
        // A LAN server started earlier in this process keeps serving; restore its pairing.
        val runningPairing = core.lanServerPairing().getOrNull()
        if (runningPairing != null) {
            lanRunning = true
            lanPairing = runningPairing
            lanServerPairingStored = runningPairing
        }
        stateLoaded = true
    }

    LaunchedEffect(tlsMode, tlsPin, stateLoaded) {
        if (!stateLoaded) return@LaunchedEffect
        // Debounce so typing a fingerprint does not touch Android Keystore on every keystroke.
        delay(350)
        persistTls()
    }

    fun rememberCreds() {
        SecureSecretStore.put(context, SECRET_SYNC_SERVER, serverUrl.trim())
        SecureSecretStore.put(context, SECRET_SYNC_USER, username.trim())
        SecureSecretStore.put(context, SECRET_SYNC_PASSWORD, password)
    }

    fun saveSession(raw: String) {
        sessionJson = raw
        SecureSecretStore.put(context, SECRET_SYNC_SESSION, raw)
    }

    suspend fun ensureSession(): Result<String> {
        val current = sessionJson
        val parsed = parseSyncSession(current)
        if (parsed != null &&
            parsed.username == username.trim() &&
            parsed.serverUrl == serverUrl.trim()
        ) {
            return Result.success(current!!)
        }
        return core
            .syncLoginJsonTls(
                serverUrl.trim(),
                username.trim(),
                password,
                tlsMode,
                tlsPin.trim().takeIf { it.isNotEmpty() },
            ).onSuccess {
                saveSession(it)
                rememberCreds()
            }
    }

    fun probeTls() {
        if (tlsBusy) return
        val url = serverUrl.trim()
        if (url.isEmpty()) {
            onMessage("Укажите URL сервера синхронизации")
            return
        }
        persistTls()
        val mode = tlsMode
        val pin = tlsPin.trim().takeIf { it.isNotEmpty() }
        tlsBusy = true
        scope.launch {
            core.syncProbeTls(url, mode, pin).fold(
                onSuccess = { raw ->
                    tlsProbeText =
                        when (val outcome = parseTlsProbe(raw)) {
                            is TlsProbeOutcome.NotApplicable ->
                                "TLS: не применяется (HTTP или режим System)"
                            is TlsProbeOutcome.Invalid ->
                                "TLS: неожиданный ответ ядра: ${outcome.raw}"
                            is TlsProbeOutcome.Peer -> {
                                val info = outcome.info
                                buildString {
                                    appendLine("SPKI SHA-256: ${info.spkiSha256Hex}")
                                    if (info.subject.isNotEmpty()) appendLine("Subject: ${info.subject}")
                                    if (info.issuer.isNotEmpty()) appendLine("Issuer: ${info.issuer}")
                                    append(
                                        "Действует: ${formatTlsTimestamp(info.notBeforeMs)} — " +
                                            formatTlsTimestamp(info.notAfterMs),
                                    )
                                }
                            }
                        }
                    onMessage("TLS-проверка выполнена")
                },
                onFailure = {
                    tlsProbeText = "Ошибка TLS-проверки: ${it.message}"
                    onMessage(tlsProbeText!!)
                },
            )
            tlsBusy = false
        }
    }

    fun push() {
        if (busy) return
        val url = serverUrl.trim()
        val user = username.trim()
        if (url.isEmpty() || user.isEmpty() || password.isEmpty()) {
            onMessage("Укажите сервер, логин и пароль")
            return
        }
        persistTls()
        busy = true
        scope.launch {
            val sessionResult = ensureSession()
            val session = sessionResult.getOrNull()
            if (session == null) {
                onMessage(sessionResult.exceptionOrNull()?.message ?: "login failed")
                busy = false
                return@launch
            }
            val keys = core.syncDeriveKeysJson(user, password).getOrNull()?.let { parseSyncKeys(it) }
            if (keys == null) {
                onMessage("Не удалось получить ключ шифрования")
                busy = false
                return@launch
            }
            val localDocsJson = withContext(Dispatchers.IO) { db.localSyncDocumentsJson() }
            val snapshot =
                core
                    .syncEncryptSnapshotJson(keys.encryptionKeyHex, localDocsJson, "omnimusic-android")
                    .getOrNull()
            if (snapshot == null) {
                onMessage("Не удалось зашифровать снимок")
                busy = false
                return@launch
            }
            core
                .syncPushJsonTls(
                    session,
                    snapshot,
                    tlsMode,
                    tlsPin.trim().takeIf { it.isNotEmpty() },
                ).fold(
                    onSuccess = {
                        val count = parseSyncDocuments(localDocsJson).size
                        statusText = "Отправлено документов: $count"
                        onMessage(statusText!!)
                    },
                    onFailure = {
                        statusText = "Ошибка push: ${it.message}"
                        onMessage(statusText!!)
                    },
                )
            busy = false
        }
    }

    fun pull() {
        if (busy) return
        val url = serverUrl.trim()
        val user = username.trim()
        if (url.isEmpty() || user.isEmpty() || password.isEmpty()) {
            onMessage("Укажите сервер, логин и пароль")
            return
        }
        persistTls()
        busy = true
        scope.launch {
            val sessionResult = ensureSession()
            val session = sessionResult.getOrNull()
            if (session == null) {
                onMessage(sessionResult.exceptionOrNull()?.message ?: "login failed")
                busy = false
                return@launch
            }
            val keys = core.syncDeriveKeysJson(user, password).getOrNull()?.let { parseSyncKeys(it) }
            if (keys == null) {
                onMessage("Не удалось получить ключ шифрования")
                busy = false
                return@launch
            }
            val remoteSnapshot =
                core
                    .syncPullJsonTls(
                        session,
                        tlsMode,
                        tlsPin.trim().takeIf { it.isNotEmpty() },
                    ).fold(
                        onSuccess = { it },
                        onFailure = {
                            onMessage("Ошибка pull: ${it.message}")
                            null
                        },
                    )
            if (remoteSnapshot == null) {
                if (statusText == null) statusText = "На сервере нет снимка"
                busy = false
                return@launch
            }
            val remoteDocsJson =
                core.syncDecryptSnapshotJson(keys.encryptionKeyHex, remoteSnapshot).getOrNull()
            if (remoteDocsJson == null) {
                onMessage("Не удалось расшифровать снимок")
                busy = false
                return@launch
            }
            val localDocsJson = withContext(Dispatchers.IO) { db.localSyncDocumentsJson() }
            val merged =
                core.syncMergeDocumentsJson(localDocsJson, remoteDocsJson).getOrNull()
            if (merged == null) {
                onMessage("Не удалось объединить документы")
                busy = false
                return@launch
            }
            withContext(Dispatchers.IO) {
                db.applySyncDocuments(merged)
            }
            LibraryStore.reloadFromStorage()
            statusText = "Синхронизировано документов: ${parseSyncDocuments(merged).size}"
            onMessage(statusText!!)
            busy = false
        }
    }

    // ---- LAN Handoff / Jam -----------------------------------------------------------------

    fun localLanStateJson(): String {
        // Must run on the main thread (reads the live Media3 player snapshot).
        val snapshot = PlaybackService.currentPlaybackSnapshot()
        return buildLanPlaybackStateJson(
            title = snapshot?.title,
            artist = snapshot?.artist,
            isPlaying = snapshot?.isPlaying ?: false,
            positionMs = snapshot?.positionMs ?: 0L,
            hostName =
                android.os.Build.MODEL
                    ?.takeIf { it.isNotBlank() } ?: "OmniMusic Android",
            updatedAtMs = System.currentTimeMillis(),
        )
    }

    fun storeServerResult(started: LanServerStart) {
        lanRunning = true
        lanAddr = started.addr
        lanClientAddr = started.addr
        lanPairing = started.pairing
        lanServerPairingStored = started.pairing
        SecureSecretStore.put(context, SECRET_LAN_SERVER_PAIRING, started.pairing)
        SecureSecretStore.put(context, SECRET_LAN_SERVER_ADDR, started.addr)
        SecureSecretStore.put(context, SECRET_LAN_CLIENT_ADDR, started.addr)
    }

    fun startLanServer() {
        if (lanServerBusy) return
        val port = lanPort.trim().toIntOrNull()
        if (port == null || port !in 1..65535) {
            onMessage("Укажите порт LAN-сервера (1–65535)")
            return
        }
        val useTls = lanUseTls
        val pairingForStart = lanServerPairingForStart(lanServerPairingStored, useTls)
        lanServerBusy = true
        scope.launch {
            val initial = localLanStateJson()
            core
                .lanServerStartAuthenticated(
                    port = port.toUShort(),
                    initialJson = initial,
                    pairingJson = pairingForStart,
                    bindLan = true,
                    useTls = useTls,
                ).fold(
                    onSuccess = { raw ->
                        val started = parseLanServerStart(raw)
                        if (started == null) {
                            // Stop the server instead of leaving it running with a pairing we
                            // could not capture for the UI and SecureSecretStore.
                            core.lanServerStop()
                            lanRunning = false
                            lanServerStatus = "LAN-сервер: неожиданный ответ ядра"
                        } else {
                            storeServerResult(started)
                            lanServerStatus =
                                "LAN-сервер запущен: ${started.addr}${if (useTls) " (TLS)" else ""}"
                        }
                    },
                    onFailure = {
                        lanRunning = false
                        lanServerStatus = "LAN-сервер: ${it.message}"
                    },
                )
            onMessage(lanServerStatus ?: "LAN-сервер")
            lanServerBusy = false
        }
    }

    fun stopLanServer() {
        if (lanServerBusy) return
        lanServerBusy = true
        scope.launch {
            core.lanServerStop().fold(
                onSuccess = { stopped ->
                    lanRunning = false
                    lanServerStatus =
                        if (stopped) "LAN-сервер остановлен" else "LAN-сервер не был запущен"
                },
                onFailure = { lanServerStatus = "Остановка LAN-сервера: ${it.message}" },
            )
            onMessage(lanServerStatus ?: "LAN-сервер")
            lanServerBusy = false
        }
    }

    fun generateLanPairing() {
        if (lanServerBusy) return
        val wasRunning = lanRunning
        val requestedPort = lanPort.trim().toIntOrNull()?.takeIf { it in 1..65535 }
        if (wasRunning && requestedPort == null) {
            // Invalid port while running: keep the running server and stored pairing untouched.
            onMessage("Укажите порт LAN-сервера (1–65535)")
            return
        }
        val restartPort = requestedPort ?: LAN_DEFAULT_PORT
        val useTls = lanUseTls
        lanServerBusy = true
        scope.launch {
            val generated = core.lanPairingGenerate().getOrNull()
            if (generated == null) {
                lanServerStatus = "Не удалось сгенерировать пейринг"
                onMessage(lanServerStatus!!)
                lanServerBusy = false
                return@launch
            }
            if (wasRunning) {
                // Restart with the fresh pairing BEFORE persisting anything: only the canonical
                // pairing returned by the server (TLS fingerprint included) is stored, so the
                // stored pairing can never desync from the running server.
                val initial = localLanStateJson()
                core
                    .lanServerStartAuthenticated(
                        port = restartPort.toUShort(),
                        initialJson = initial,
                        pairingJson = generated,
                        bindLan = true,
                        useTls = useTls,
                    ).fold(
                        onSuccess = { raw ->
                            val started = parseLanServerStart(raw)
                            if (started == null) {
                                core.lanServerStop()
                                lanRunning = false
                                lanServerStatus = "LAN-сервер: неожиданный ответ ядра"
                            } else {
                                storeServerResult(started)
                                lanServerStatus = "LAN-сервер перезапущен с новым пейрингом: ${started.addr}"
                            }
                        },
                        onFailure = {
                            // The previous server was stopped by the failed restart; the stored
                            // pairing stays as it was so a later start reuses it consistently.
                            lanRunning = false
                            lanServerStatus = "Перезапуск LAN-сервера: ${it.message}"
                        },
                    )
            } else {
                val canonical = core.lanPairingParse(generated).getOrNull()
                if (canonical == null) {
                    lanServerStatus = "Не удалось нормализовать пейринг"
                } else {
                    lanPairing = canonical
                    lanServerPairingStored = canonical
                    SecureSecretStore.put(context, SECRET_LAN_SERVER_PAIRING, canonical)
                    lanServerStatus = "Сгенерирован новый пейринг (сервер не запущен)"
                }
            }
            onMessage(lanServerStatus ?: "Пейринг")
            lanServerBusy = false
        }
    }

    fun persistClientInputs(
        addr: String,
        pairingJson: String,
    ) {
        SecureSecretStore.put(context, SECRET_LAN_CLIENT_ADDR, addr)
        SecureSecretStore.put(context, SECRET_LAN_CLIENT_PAIRING, pairingJson)
    }

    fun requireClientInputs(): Pair<String, String>? {
        val addr = lanClientAddr.trim()
        val pairing = lanClientPairing.trim()
        if (addr.isEmpty() || pairing.isEmpty()) {
            onMessage("Укажите адрес пира и pairing JSON")
            return null
        }
        return addr to pairing
    }

    suspend fun normalizedClientPairing(raw: String): String? =
        core.lanPairingParse(raw).fold(
            onSuccess = { it },
            onFailure = {
                onMessage("Некорректный pairing: ${it.message}")
                null
            },
        )

    fun lanClientPing() {
        if (lanClientBusy) return
        val inputs = requireClientInputs() ?: return
        val (addr, rawPairing) = inputs
        lanClientBusy = true
        scope.launch {
            val pairing = normalizedClientPairing(rawPairing)
            if (pairing == null) {
                lanClientBusy = false
                return@launch
            }
            persistClientInputs(addr, pairing)
            core.lanClientPingJson(addr, pairing).fold(
                onSuccess = { raw ->
                    val summary = parseLanPing(raw)
                    lanPingText =
                        if (summary == null) {
                            "Ping: неожиданный ответ ядра: $raw"
                        } else {
                            "Ping $addr: RTT ${summary.rttMs} мс · смещение ${summary.offsetMs} мс · " +
                                "время пира ${summary.serverTimeMs} мс"
                        }
                },
                onFailure = { lanPingText = "Ping: ${it.message}" },
            )
            onMessage(lanPingText ?: "Ping")
            lanClientBusy = false
        }
    }

    fun lanClientFetchState() {
        if (lanClientBusy) return
        val inputs = requireClientInputs() ?: return
        val (addr, rawPairing) = inputs
        lanClientBusy = true
        scope.launch {
            val pairing = normalizedClientPairing(rawPairing)
            if (pairing == null) {
                lanClientBusy = false
                return@launch
            }
            persistClientInputs(addr, pairing)
            core.lanClientGetStateJson(addr, pairing).fold(
                onSuccess = { raw ->
                    val summary = parseLanPlaybackState(raw)
                    lanRemoteStateText =
                        if (summary == null) {
                            "Состояние пира: неожиданный ответ ядра: $raw"
                        } else {
                            "Состояние пира: ${describeLanPlayback(summary)}"
                        }
                },
                onFailure = { lanRemoteStateText = "Получение состояния: ${it.message}" },
            )
            onMessage(lanRemoteStateText ?: "Состояние пира")
            lanClientBusy = false
        }
    }

    fun lanClientSendState() {
        if (lanClientBusy) return
        val inputs = requireClientInputs() ?: return
        val (addr, rawPairing) = inputs
        lanClientBusy = true
        scope.launch {
            val pairing = normalizedClientPairing(rawPairing)
            if (pairing == null) {
                lanClientBusy = false
                return@launch
            }
            persistClientInputs(addr, pairing)
            val payload = localLanStateJson()
            core.lanClientSetStateJson(addr, payload, pairing).fold(
                onSuccess = { raw ->
                    val summary = parseLanPlaybackState(raw)
                    lanSendResultText =
                        if (summary == null) {
                            "Отправлено; ответ пира: $raw"
                        } else {
                            "Пир принял LWW-состояние: ${describeLanPlayback(summary)}"
                        }
                },
                onFailure = { lanSendResultText = "Отправка состояния: ${it.message}" },
            )
            onMessage(lanSendResultText ?: "Состояние отправлено")
            lanClientBusy = false
        }
    }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        item(key = "sync-creds") {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("E2EE-синхронизация", style = MaterialTheme.typography.titleMedium)
                Text(
                    "Zero-knowledge: ключ выводится из логина/пароля (Argon2id) и хранится только в Android Keystore. " +
                        "Пароль и сессия — только в SecureSecretStore.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                OutlinedTextField(
                    value = serverUrl,
                    onValueChange = { serverUrl = it },
                    label = { Text("URL сервера синхронизации") },
                    singleLine = true,
                    enabled = !busy,
                    modifier = Modifier.fillMaxWidth(),
                )
                Text("TLS / сертификат сервера", style = MaterialTheme.typography.titleSmall)
                Row(
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    SyncTlsMode.ALL.forEach { mode ->
                        FilterChip(
                            selected = SyncTlsMode.normalize(tlsMode) == mode,
                            onClick = {
                                tlsMode = mode
                                tlsProbeText = null
                            },
                            label = { Text(SyncTlsMode.label(mode)) },
                            enabled = !busy && !tlsBusy,
                        )
                    }
                }
                if (SyncTlsMode.requiresPin(tlsMode)) {
                    OutlinedTextField(
                        value = tlsPin,
                        onValueChange = { tlsPin = it },
                        label = { Text("SPKI SHA-256 pin (64 hex)") },
                        singleLine = true,
                        enabled = !busy && !tlsBusy,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Text(
                        "Pin проверяется TLS-рукопожатием до отправки логина/пароля; " +
                            "hostname и срок действия сертификата всё равно валидируются.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                } else {
                    Text(
                        "System: системные корневые сертификаты (публичный CA). " +
                            "Для самоподписанного сервера выберите Pinned или Self-signed и укажите SPKI pin.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(
                        onClick = { probeTls() },
                        enabled = !busy && !tlsBusy,
                        modifier = Modifier.weight(1f),
                    ) { Text(if (tlsBusy) "Проверка TLS…" else "Проверить TLS") }
                }
                tlsProbeText?.let { text ->
                    SelectionContainer {
                        Text(
                            text,
                            style = MaterialTheme.typography.bodySmall,
                            fontFamily = FontFamily.Monospace,
                        )
                    }
                }
                OutlinedTextField(
                    value = username,
                    onValueChange = { username = it },
                    label = { Text("Логин") },
                    singleLine = true,
                    enabled = !busy,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = password,
                    onValueChange = { password = it },
                    label = { Text("Пароль") },
                    singleLine = true,
                    enabled = !busy,
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(
                        onClick = {
                            if (busy) return@OutlinedButton
                            val url = serverUrl.trim()
                            val user = username.trim()
                            if (url.isEmpty() || user.isEmpty() || password.isEmpty()) {
                                onMessage("Укажите сервер, логин и пароль")
                                return@OutlinedButton
                            }
                            persistTls()
                            busy = true
                            val pin = tlsPin.trim().takeIf { it.isNotEmpty() }
                            val mode = tlsMode
                            scope.launch {
                                core.syncRegisterTls(url, user, password, mode, pin).fold(
                                    onSuccess = {
                                        rememberCreds()
                                        statusText = "Пользователь зарегистрирован"
                                        onMessage(statusText!!)
                                    },
                                    onFailure = {
                                        statusText = "Регистрация: ${it.message}"
                                        onMessage(statusText!!)
                                    },
                                )
                                busy = false
                            }
                        },
                        enabled = !busy,
                        modifier = Modifier.weight(1f),
                    ) { Text("Регистрация") }
                    OutlinedButton(
                        onClick = {
                            if (busy) return@OutlinedButton
                            val url = serverUrl.trim()
                            val user = username.trim()
                            if (url.isEmpty() || user.isEmpty() || password.isEmpty()) {
                                onMessage("Укажите сервер, логин и пароль")
                                return@OutlinedButton
                            }
                            persistTls()
                            busy = true
                            val pin = tlsPin.trim().takeIf { it.isNotEmpty() }
                            val mode = tlsMode
                            scope.launch {
                                core.syncLoginJsonTls(url, user, password, mode, pin).fold(
                                    onSuccess = {
                                        saveSession(it)
                                        rememberCreds()
                                        statusText = "Вход выполнен: ${parseSyncSession(it)?.username.orEmpty()}"
                                        onMessage(statusText!!)
                                    },
                                    onFailure = {
                                        statusText = "Вход: ${it.message}"
                                        onMessage(statusText!!)
                                    },
                                )
                                busy = false
                            }
                        },
                        enabled = !busy,
                        modifier = Modifier.weight(1f),
                    ) { Text("Войти") }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        onClick = { push() },
                        enabled = !busy,
                        modifier = Modifier.weight(1f),
                    ) { Text("Push") }
                    Button(
                        onClick = { pull() },
                        enabled = !busy,
                        modifier = Modifier.weight(1f),
                    ) { Text("Pull") }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(
                        onClick = {
                            val session = sessionJson ?: return@OutlinedButton
                            if (busy) return@OutlinedButton
                            busy = true
                            val pin = tlsPin.trim().takeIf { it.isNotEmpty() }
                            val mode = tlsMode
                            scope.launch {
                                core.syncLogoutJsonTls(session, mode, pin).fold(
                                    onSuccess = {
                                        SecureSecretStore.remove(context, SECRET_SYNC_SESSION)
                                        sessionJson = null
                                        statusText = "Сессия закрыта"
                                        onMessage(statusText!!)
                                    },
                                    onFailure = {
                                        statusText = "Выход: ${it.message}"
                                        onMessage(statusText!!)
                                    },
                                )
                                busy = false
                            }
                        },
                        enabled = !busy && sessionJson != null,
                        modifier = Modifier.weight(1f),
                    ) { Text("Выйти") }
                    OutlinedButton(
                        onClick = {
                            SecureSecretStore.remove(context, SECRET_SYNC_SESSION)
                            sessionJson = null
                            onMessage("Локальная сессия очищена")
                        },
                        enabled = !busy && sessionJson != null,
                        modifier = Modifier.weight(1f),
                    ) { Text("Сбросить сессию") }
                }
                if (busy) {
                    CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                }
                statusText?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall)
                }
            }
        }
        item(key = "backup") {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                HorizontalDivider()
                Text("Резервная копия (Argon2id + AES-256-GCM)", style = MaterialTheme.typography.titleSmall)
                OutlinedTextField(
                    value = backupPassword,
                    onValueChange = { backupPassword = it },
                    label = { Text("Пароль резервной копии") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = backupPlain,
                    onValueChange = { backupPlain = it },
                    label = { Text("Открытые данные") },
                    minLines = 2,
                    maxLines = 4,
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        onClick = {
                            if (backupPassword.isEmpty() || backupPlain.isEmpty()) return@Button
                            scope.launch {
                                core.backupEncrypt(backupPassword, backupPlain).fold(
                                    onSuccess = {
                                        backupEnvelope = it
                                        onMessage("Данные зашифрованы")
                                    },
                                    onFailure = { onMessage(it.message ?: "encrypt failed") },
                                )
                            }
                        },
                        modifier = Modifier.weight(1f),
                    ) { Text("Зашифровать") }
                    OutlinedButton(
                        onClick = {
                            if (backupPassword.isEmpty() || backupEnvelope.isBlank()) return@OutlinedButton
                            scope.launch {
                                core.backupDecrypt(backupPassword, backupEnvelope).fold(
                                    onSuccess = {
                                        backupPlain = it
                                        onMessage("Данные расшифрованы")
                                    },
                                    onFailure = { onMessage(it.message ?: "decrypt failed") },
                                )
                            }
                        },
                        modifier = Modifier.weight(1f),
                    ) { Text("Расшифровать") }
                }
                OutlinedTextField(
                    value = backupEnvelope,
                    onValueChange = { backupEnvelope = it },
                    label = { Text("Конверт JSON") },
                    minLines = 2,
                    maxLines = 4,
                    modifier = Modifier.fillMaxWidth(),
                )
                if (backupEnvelope.isNotBlank() && backupEnvelope.length <= 400) {
                    Text(
                        backupEnvelope,
                        style = MaterialTheme.typography.labelSmall,
                        maxLines = 3,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
        item(key = "lan") {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                HorizontalDivider()
                Text("LAN Handoff / Jam", style = MaterialTheme.typography.titleSmall)
                Text(
                    "Приём и передача состояния воспроизведения по локальной сети: " +
                        "HMAC-SHA256 подпись запросов, pairing-токен, защита от повторов и " +
                        "опциональный TLS с pin сертификата в pairing.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        "LAN-приём (HMAC + pairing)",
                        style = MaterialTheme.typography.bodyMedium,
                        modifier = Modifier.weight(1f),
                    )
                    Switch(
                        checked = lanServerEnabled,
                        onCheckedChange = { enabled ->
                            lanServerEnabled = enabled
                            if (!enabled && lanRunning) stopLanServer()
                        },
                        enabled = !lanServerBusy,
                    )
                }
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        "TLS (самоподписанный сертификат + pin в pairing)",
                        style = MaterialTheme.typography.bodyMedium,
                        modifier = Modifier.weight(1f),
                    )
                    Checkbox(
                        checked = lanUseTls,
                        onCheckedChange = { lanUseTls = it },
                        enabled = !lanServerBusy && !lanRunning,
                    )
                }
                OutlinedTextField(
                    value = lanPort,
                    onValueChange = { lanPort = it.filter { ch -> ch.isDigit() }.take(5) },
                    label = { Text("Порт LAN-сервера") },
                    singleLine = true,
                    enabled = lanServerEnabled && !lanServerBusy,
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        onClick = { startLanServer() },
                        enabled = lanServerEnabled && !lanServerBusy,
                        modifier = Modifier.weight(1f),
                    ) { Text(if (lanRunning) "Перезапустить" else "Запустить LAN-сервер") }
                    OutlinedButton(
                        onClick = { stopLanServer() },
                        enabled = lanRunning && !lanServerBusy,
                        modifier = Modifier.weight(1f),
                    ) { Text("Стоп") }
                }
                OutlinedButton(
                    onClick = { generateLanPairing() },
                    enabled = !lanServerBusy,
                    modifier = Modifier.fillMaxWidth(),
                ) { Text("Новый пейринг") }
                lanServerStatus?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
                if (lanRunning && lanAddr.isNotBlank()) {
                    Text(
                        "Адрес LAN-сервера: $lanAddr",
                        style = MaterialTheme.typography.bodySmall,
                        fontFamily = FontFamily.Monospace,
                    )
                }
                lanPairing?.let { pairing ->
                    Text("Pairing JSON (передайте пиру):", style = MaterialTheme.typography.bodySmall)
                    SelectionContainer {
                        Text(
                            pairing,
                            style = MaterialTheme.typography.bodySmall,
                            fontFamily = FontFamily.Monospace,
                        )
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(
                            onClick = { copyToClipboard(context, "OmniMusic LAN pairing", pairing) },
                            modifier = Modifier.weight(1f),
                        ) { Text("Копировать pairing") }
                        OutlinedButton(
                            onClick = {
                                if (lanAddr.isNotBlank()) {
                                    lanClientAddr = lanAddr
                                    lanClientPairing = pairing
                                    persistClientInputs(lanAddr, pairing)
                                }
                            },
                            enabled = lanAddr.isNotBlank(),
                            modifier = Modifier.weight(1f),
                        ) { Text("Заполнить клиента") }
                    }
                }
                if (lanRunning) {
                    Text(
                        "Состояние LAN-сервера обновляется при смене трека и воспроизведения.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                HorizontalDivider()
                Text("LAN-обнаружение (UDP + mDNS)", style = MaterialTheme.typography.titleSmall)
                OutlinedButton(
                    onClick = {
                        if (lanBusy) return@OutlinedButton
                        val port = lanPort.trim().toIntOrNull()?.takeIf { it in 1..65535 } ?: LAN_DEFAULT_PORT
                        lanBusy = true
                        scope.launch {
                            core.lanDiscover(1500uL, port.toUShort()).fold(
                                onSuccess = { hosts ->
                                    peers = hosts.map { "$it:$port" }
                                    if (peers.isEmpty()) onMessage("LAN: пиры не найдены")
                                },
                                onFailure = { onMessage(it.message ?: "LAN discovery failed") },
                            )
                            lanBusy = false
                        }
                    },
                    enabled = !lanBusy,
                    modifier = Modifier.fillMaxWidth(),
                ) { Text(if (lanBusy) "Поиск…" else "Найти пиры") }
                peers.forEach { peer ->
                    Text("Пир: $peer", style = MaterialTheme.typography.bodySmall)
                }
                HorizontalDivider()
                Text("LAN-клиент (Handoff)", style = MaterialTheme.typography.titleSmall)
                OutlinedTextField(
                    value = lanClientAddr,
                    onValueChange = { lanClientAddr = it },
                    label = { Text("Адрес пира (ip:порт)") },
                    singleLine = true,
                    enabled = !lanClientBusy,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = lanClientPairing,
                    onValueChange = { lanClientPairing = it },
                    label = { Text("Pairing JSON (из QR / буфера обмена)") },
                    enabled = !lanClientBusy,
                    minLines = 2,
                    maxLines = 4,
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(
                        onClick = { lanClientPing() },
                        enabled = !lanClientBusy,
                        modifier = Modifier.weight(1f),
                    ) { Text("Ping") }
                    OutlinedButton(
                        onClick = { lanClientFetchState() },
                        enabled = !lanClientBusy,
                        modifier = Modifier.weight(1f),
                    ) { Text("Получить состояние") }
                }
                Button(
                    onClick = { lanClientSendState() },
                    enabled = !lanClientBusy,
                    modifier = Modifier.fillMaxWidth(),
                ) { Text("Отправить состояние") }
                if (lanClientBusy) {
                    CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                }
                lanPingText?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace)
                }
                lanRemoteStateText?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall)
                }
                lanSendResultText?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall)
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Library tab: playlists / import / chords / lyrics
// ---------------------------------------------------------------------------------------------

@Composable
internal fun LibraryTab(
    core: OmniCore,
    controller: MediaController?,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val db = remember { OmniDatabase.get(context) }

    var playlists by remember { mutableStateOf<List<PlaylistRecord>>(emptyList()) }
    var selectedPlaylist by remember { mutableStateOf<PlaylistRecord?>(null) }
    var playlistTracks by remember { mutableStateOf<List<PlaylistTrackRecord>>(emptyList()) }
    var newPlaylistName by rememberSaveable { mutableStateOf("") }
    var currentMediaItem by remember { mutableStateOf<MediaItem?>(null) }
    var playlistDialogTrack by remember { mutableStateOf<TrackRecord?>(null) }

    var importText by rememberSaveable { mutableStateOf("") }
    var importHint by rememberSaveable { mutableStateOf("") }
    var parsedJson by remember { mutableStateOf<String?>(null) }
    var parsedSummary by remember { mutableStateOf<String?>(null) }
    var importReport by remember { mutableStateOf<ImportReportData?>(null) }
    var importBusy by remember { mutableStateOf(false) }

    var chordQuery by rememberSaveable { mutableStateOf("") }
    var chordSheetJson by remember { mutableStateOf<String?>(null) }
    var chordSheet by remember { mutableStateOf<ChordSheetData?>(null) }
    var plainChordText by rememberSaveable { mutableStateOf("") }
    var chordsBusy by remember { mutableStateOf(false) }

    var lyricTitle by rememberSaveable { mutableStateOf("") }
    var lyricArtist by rememberSaveable { mutableStateOf("") }
    var lyricAlbum by rememberSaveable { mutableStateOf("") }
    var lyricTranslate by rememberSaveable { mutableStateOf("") }
    var lyricData by remember { mutableStateOf<LyricsData?>(null) }
    var lyricBusy by remember { mutableStateOf(false) }
    var lrcText by rememberSaveable { mutableStateOf("") }
    var lrcLines by remember { mutableStateOf<List<SyncedLyricLine>>(emptyList()) }
    var positionMs by remember { mutableLongStateOf(0L) }

    fun refreshPlaylists() {
        playlists = runCatching { db.listPlaylists() }.getOrDefault(emptyList())
        selectedPlaylist?.let { selected ->
            playlistTracks = runCatching { db.playlistTracks(selected.id) }.getOrDefault(emptyList())
        }
    }

    LaunchedEffect(Unit) { refreshPlaylists() }
    DisposableEffect(controller) {
        val active = controller
        if (active == null) {
            currentMediaItem = null
            onDispose {}
        } else {
            currentMediaItem = active.currentMediaItem
            val listener =
                object : Player.Listener {
                    override fun onMediaItemTransition(
                        mediaItem: MediaItem?,
                        reason: Int,
                    ) {
                        currentMediaItem = mediaItem
                    }

                    override fun onMediaMetadataChanged(mediaMetadata: MediaMetadata) {
                        currentMediaItem = active.currentMediaItem
                    }
                }
            active.addListener(listener)
            onDispose { active.removeListener(listener) }
        }
    }
    LaunchedEffect(lyricData?.lines) {
        if (lyricData?.lines.isNullOrEmpty()) return@LaunchedEffect
        while (true) {
            positionMs = runCatching { controller?.currentPosition ?: 0L }.getOrDefault(0L)
            delay(500)
        }
    }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        item(key = "now-playing") {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("Сейчас играет", style = MaterialTheme.typography.titleMedium)
                val item = currentMediaItem
                if (item == null) {
                    Text(
                        "Ничего не воспроизводится",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                } else {
                    val canvasEnabled = NativeFeatureSettings.spotifyCanvasEnabled(context)
                    val spotifyTrackId = sourceHintsFromBundle(item.mediaMetadata.extras)["spotify"]
                    Card(
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Column(modifier = Modifier.fillMaxWidth()) {
                            if (canvasEnabled && !spotifyTrackId.isNullOrBlank()) {
                                SpotifyCanvasBackdrop(
                                    core = core,
                                    spotifyTrackId = spotifyTrackId,
                                    modifier =
                                        Modifier
                                            .fillMaxWidth()
                                            .height(160.dp),
                                )
                            }
                            Row(
                                modifier = Modifier.fillMaxWidth().padding(10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        item.mediaMetadata.title?.toString() ?: item.mediaId,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Text(
                                        item.mediaMetadata.artist
                                            ?.toString()
                                            .orEmpty()
                                            .ifBlank { "—" },
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                                OutlinedButton(
                                    onClick = {
                                        playlistDialogTrack = LibraryStore.mediaItemToTrackRecord(item)
                                    },
                                ) { Text("Добавить в плейлист") }
                            }
                        }
                    }
                }
            }
        }
        item(key = "playlists") {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("Плейлисты", style = MaterialTheme.typography.titleMedium)
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    OutlinedTextField(
                        value = newPlaylistName,
                        onValueChange = { newPlaylistName = it },
                        label = { Text("Новый плейлист") },
                        singleLine = true,
                        modifier = Modifier.weight(1f),
                    )
                    Button(
                        onClick = {
                            val name = newPlaylistName.trim()
                            if (name.isEmpty()) return@Button
                            db.createPlaylist(name)
                            newPlaylistName = ""
                            refreshPlaylists()
                        },
                        enabled = newPlaylistName.isNotBlank(),
                    ) { Text("Создать") }
                }
                if (playlists.isEmpty()) {
                    Text(
                        "Плейлистов пока нет",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                playlists.forEach { playlist ->
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        TextButton(
                            onClick = {
                                selectedPlaylist = playlist
                                playlistTracks =
                                    runCatching { db.playlistTracks(playlist.id) }.getOrDefault(emptyList())
                            },
                            modifier = Modifier.weight(1f),
                        ) {
                            Text(
                                "${playlist.name} (${playlist.trackCount})",
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        TextButton(
                            onClick = {
                                db.deletePlaylist(playlist.id)
                                if (selectedPlaylist?.id == playlist.id) {
                                    selectedPlaylist = null
                                    playlistTracks = emptyList()
                                }
                                refreshPlaylists()
                            },
                        ) { Text("Удалить") }
                    }
                }
                selectedPlaylist?.let { playlist ->
                    Text(
                        "Треки: ${playlist.name}",
                        style = MaterialTheme.typography.labelLarge,
                        modifier = Modifier.padding(top = 4.dp),
                    )
                    if (playlistTracks.isEmpty()) {
                        Text(
                            "Плейлист пуст",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    playlistTracks.forEach { track ->
                        Card(
                            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth().padding(10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(track.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    Text(
                                        track.artists.joinToString(", ").ifBlank { "Неизвестный исполнитель" },
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                                TextButton(
                                    onClick = {
                                        playlistDialogTrack = playlistTrackRecord(track)
                                    },
                                ) { Text("В плейлист") }
                                TextButton(
                                    onClick = {
                                        val query =
                                            listOf(track.title, track.artists.joinToString(" "))
                                                .filter { it.isNotBlank() }
                                                .joinToString(" ")
                                        val mediaId =
                                            when {
                                                !track.localPath.isNullOrBlank() -> "local:${track.id}"
                                                !track.youtubeId.isNullOrBlank() -> {
                                                    MediaIds.ytmTrack(track.youtubeId)
                                                }
                                                else -> "search:${track.id}"
                                            }
                                        val builder =
                                            MediaItem
                                                .Builder()
                                                .setMediaId(mediaId)
                                                .setMediaMetadata(
                                                    MediaMetadata
                                                        .Builder()
                                                        .setTitle(track.title)
                                                        .setArtist(track.artists.joinToString(", "))
                                                        .setAlbumTitle(track.album)
                                                        .setDurationMs(track.durationMs)
                                                        .setIsBrowsable(false)
                                                        .setIsPlayable(true)
                                                        .build(),
                                                )
                                        if (!track.localPath.isNullOrBlank()) {
                                            builder.setUri(Uri.fromFile(File(track.localPath)))
                                        }
                                        if (track.localPath.isNullOrBlank() &&
                                            track.youtubeId.isNullOrBlank()
                                        ) {
                                            builder.setRequestMetadata(
                                                MediaItem.RequestMetadata
                                                    .Builder()
                                                    .setSearchQuery(query)
                                                    .build(),
                                            )
                                        }
                                        controller?.setMediaItem(builder.build())
                                        controller?.prepare()
                                        controller?.play()
                                    },
                                    enabled = controller != null,
                                ) { Text("Играть") }
                            }
                        }
                    }
                }
            }
        }
        item(key = "import") {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                HorizontalDivider()
                Text("Импорт плейлиста", style = MaterialTheme.typography.titleMedium)
                OutlinedTextField(
                    value = importText,
                    onValueChange = { importText = it },
                    label = { Text("Текст списка (Artist - Title, M3U, CSV, JSON)") },
                    minLines = 3,
                    maxLines = 6,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = importHint,
                    onValueChange = { importHint = it },
                    label = { Text("Источник (необязательно: spotify, deezer, ...)") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(
                        onClick = {
                            if (importText.isBlank()) return@OutlinedButton
                            scope.launch {
                                core.importParseJson(importText, importHint.trim().takeIf { it.isNotEmpty() }).fold(
                                    onSuccess = { raw ->
                                        parsedJson = raw
                                        importReport = null
                                        val summary =
                                            runCatching {
                                                val obj = JSONObject(raw)
                                                val entries = obj.optJSONArray("entries")?.length() ?: 0
                                                "Разобрано: ${obj.optString("source")} · записей: $entries"
                                            }.getOrDefault("Разобрано")
                                        parsedSummary = summary
                                    },
                                    onFailure = { onMessage(it.message ?: "import parse failed") },
                                )
                            }
                        },
                        enabled = importText.isNotBlank(),
                        modifier = Modifier.weight(1f),
                    ) { Text("Разобрать") }
                    Button(
                        onClick = {
                            val parsed = parsedJson ?: return@Button
                            if (importBusy) return@Button
                            importBusy = true
                            scope.launch {
                                core.importMatchJson(parsed, 10u).fold(
                                    onSuccess = { raw ->
                                        val report = parseImportReport(raw)
                                        importReport = report
                                        if (report.tracks.isNotEmpty()) {
                                            var playlistId: String? = null
                                            runCatching {
                                                playlistId =
                                                    db.createPlaylist(
                                                        report.suggestedPlaylistName(),
                                                        "Импорт ${report.source}: ${report.matched}/${report.total}",
                                                    )
                                                for (track in report.tracks) {
                                                    val trackId =
                                                        track.id
                                                            ?: "${report.source}:${track.title}:${track.artists.joinToString(
                                                                ",",
                                                            )}"
                                                    db.addTrackToPlaylist(
                                                        playlistId!!,
                                                        TrackRecord(
                                                            id = trackId,
                                                            title = track.title,
                                                            artists = track.artists,
                                                            album = track.album,
                                                            durationMs = track.durationMs,
                                                            isrc = track.isrc,
                                                            isExplicit = track.isExplicit,
                                                            sourceHints =
                                                                track.youtubeId
                                                                    ?.takeIf { it.isNotBlank() }
                                                                    ?.let { mapOf("youtube" to it) }
                                                                    .orEmpty(),
                                                        ),
                                                    )
                                                }
                                                db.saveImportJob(
                                                    source = report.source,
                                                    input = importText.take(1024),
                                                    status = "done",
                                                    total = report.total,
                                                    matched = report.matched,
                                                    reportJson =
                                                        JSONObject()
                                                            .apply {
                                                                put("playlist_id", playlistId)
                                                                put("matched", report.matched)
                                                                put("total", report.total)
                                                            }.toString(),
                                                )
                                            }.onFailure { onMessage("Сохранение плейлиста: ${it.message}") }
                                            refreshPlaylists()
                                        }
                                        onMessage("Сопоставлено ${report.matched} из ${report.total}")
                                    },
                                    onFailure = { onMessage(it.message ?: "import match failed") },
                                )
                                importBusy = false
                            }
                        },
                        enabled = parsedJson != null && !importBusy,
                        modifier = Modifier.weight(1f),
                    ) { Text(if (importBusy) "Сопоставление…" else "Создать плейлист") }
                }
                parsedSummary?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall)
                }
                importReport?.let { report ->
                    Text(
                        "Итог: ${report.matched} / ${report.total}; ошибки: ${report.errors.size}",
                        style = MaterialTheme.typography.bodySmall,
                    )
                    report.tracks.take(10).forEach { track ->
                        Text(
                            "${track.title} — ${track.artists.joinToString(", ")}",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }
        item(key = "chords") {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                HorizontalDivider()
                Text("Аккорды", style = MaterialTheme.typography.titleMedium)
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    OutlinedTextField(
                        value = chordQuery,
                        onValueChange = { chordQuery = it },
                        label = { Text("Исполнитель — название") },
                        singleLine = true,
                        modifier = Modifier.weight(1f),
                    )
                    Button(
                        onClick = {
                            if (chordQuery.isBlank() || chordsBusy) return@Button
                            chordsBusy = true
                            scope.launch {
                                core.chordsFetchAmdm(chordQuery.trim()).fold(
                                    onSuccess = { raw ->
                                        chordSheetJson = raw
                                        val sheet = parseChordSheet(raw)
                                        chordSheet = sheet
                                        sheet?.let { runCatching { db.saveChordCache(it) } }
                                        if (sheet == null) onMessage("Аккорды не найдены")
                                    },
                                    onFailure = { onMessage(it.message ?: "chords fetch failed") },
                                )
                                chordsBusy = false
                            }
                        },
                        enabled = chordQuery.isNotBlank() && !chordsBusy,
                    ) { Text(if (chordsBusy) "Поиск…" else "Найти") }
                }
                OutlinedTextField(
                    value = plainChordText,
                    onValueChange = { plainChordText = it },
                    label = { Text("Вставить текст аккордов") },
                    minLines = 2,
                    maxLines = 4,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedButton(
                    onClick = {
                        if (plainChordText.isBlank()) return@OutlinedButton
                        scope.launch {
                            core.chordsParseJson(plainChordText, "plain").fold(
                                onSuccess = { raw ->
                                    chordSheetJson = raw
                                    val sheet = parseChordSheet(raw)
                                    chordSheet = sheet
                                    sheet?.let { runCatching { db.saveChordCache(it) } }
                                    onMessage(if (sheet != null) "Аккорды разобраны" else "Пустой лист аккордов")
                                },
                                onFailure = { onMessage(it.message ?: "chords parse failed") },
                            )
                        }
                    },
                    enabled = plainChordText.isNotBlank(),
                    modifier = Modifier.fillMaxWidth(),
                ) { Text("Разобрать текст") }
                chordSheet?.let { sheet ->
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(
                            onClick = {
                                val sheetJson = chordSheetJson ?: return@OutlinedButton
                                scope.launch {
                                    core.chordsTransposeJson(sheetJson, -1).fold(
                                        onSuccess = {
                                            chordSheetJson = it
                                            chordSheet = parseChordSheet(it)
                                        },
                                        onFailure = { onMessage(it.message ?: "transpose failed") },
                                    )
                                }
                            },
                        ) { Text("−1 тон") }
                        OutlinedButton(
                            onClick = {
                                val sheetJson = chordSheetJson ?: return@OutlinedButton
                                scope.launch {
                                    core.chordsTransposeJson(sheetJson, 1).fold(
                                        onSuccess = {
                                            chordSheetJson = it
                                            chordSheet = parseChordSheet(it)
                                        },
                                        onFailure = { onMessage(it.message ?: "transpose failed") },
                                    )
                                }
                            },
                        ) { Text("+1 тон") }
                    }
                    Text(
                        "${sheet.title.ifBlank {
                            "Без названия"
                        }} — ${sheet.artist.ifBlank { "Неизвестный исполнитель" }}" +
                            (sheet.originalKey?.let { " · тональность $it" } ?: "") +
                            " · ${sheet.format} · ${sheet.source}",
                        style = MaterialTheme.typography.bodySmall,
                    )
                    if (sheet.diagrams.isNotEmpty()) {
                        Text(
                            "Аппликатуры: ${sheet.diagrams.joinToString(", ")}",
                            style = MaterialTheme.typography.labelSmall,
                        )
                    }
                    Text(
                        sheet.content,
                        style = MaterialTheme.typography.bodySmall,
                        fontFamily = FontFamily.Monospace,
                    )
                }
            }
        }
        item(key = "lyrics") {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                HorizontalDivider()
                Text("Тексты песен", style = MaterialTheme.typography.titleMedium)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = lyricTitle,
                        onValueChange = { lyricTitle = it },
                        label = { Text("Название") },
                        singleLine = true,
                        modifier = Modifier.weight(1f),
                    )
                    OutlinedTextField(
                        value = lyricArtist,
                        onValueChange = { lyricArtist = it },
                        label = { Text("Исполнители") },
                        singleLine = true,
                        modifier = Modifier.weight(1f),
                    )
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = lyricAlbum,
                        onValueChange = { lyricAlbum = it },
                        label = { Text("Альбом") },
                        singleLine = true,
                        modifier = Modifier.weight(1f),
                    )
                    OutlinedTextField(
                        value = lyricTranslate,
                        onValueChange = { lyricTranslate = it },
                        label = { Text("Перевод (код: ru, en, ...)") },
                        singleLine = true,
                        modifier = Modifier.weight(1f),
                    )
                }
                Button(
                    onClick = {
                        val title = lyricTitle.trim()
                        if (title.isEmpty() || lyricBusy) return@Button
                        lyricBusy = true
                        scope.launch {
                            val artists = lyricArtist.split(",").map { it.trim() }.filter { it.isNotEmpty() }
                            core
                                .fetchLyrics(
                                    title = title,
                                    artists = artists,
                                    album = lyricAlbum.trim().takeIf { it.isNotEmpty() },
                                    translateTo = lyricTranslate.trim().takeIf { it.isNotEmpty() },
                                ).fold(
                                    onSuccess = { raw ->
                                        val parsed = parseLyricsBundle(raw)
                                        lyricData = parsed
                                        if (parsed == null) onMessage("Текст не найден")
                                    },
                                    onFailure = { onMessage(it.message ?: "lyrics failed") },
                                )
                            lyricBusy = false
                        }
                    },
                    enabled = lyricTitle.isNotBlank() && !lyricBusy,
                    modifier = Modifier.fillMaxWidth(),
                ) { Text(if (lyricBusy) "Загрузка…" else "Найти текст") }
                lyricData?.let { data ->
                    Text(
                        "Провайдер: ${data.provider ?: "—"}" + (data.language?.let { " · язык $it" } ?: ""),
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    if (data.lines.isNotEmpty()) {
                        val currentIndex =
                            data.lines.indexOfLast { it.timestampMs <= positionMs }.coerceAtLeast(0)
                        data.lines.forEachIndexed { index, line ->
                            val active = index == currentIndex && (controller?.isPlaying == true)
                            Text(
                                text = "${formatLyricTimestamp(line.timestampMs)}  ${line.text}",
                                style = MaterialTheme.typography.bodySmall,
                                color =
                                    if (active) {
                                        MaterialTheme.colorScheme.primary
                                    } else {
                                        MaterialTheme.colorScheme.onSurface
                                    },
                                fontWeight = if (active) FontWeight.Bold else FontWeight.Normal,
                            )
                        }
                    } else if (data.plain != null) {
                        Text(data.plain, style = MaterialTheme.typography.bodySmall)
                    }
                    if (data.translationLines.isNotEmpty()) {
                        Text("Перевод:", style = MaterialTheme.typography.labelMedium)
                        data.translationLines.forEach { line ->
                            Text(
                                "${formatLyricTimestamp(line.timestampMs)}  ${line.text}",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.secondary,
                            )
                        }
                    } else if (data.translationPlain != null) {
                        Text("Перевод:", style = MaterialTheme.typography.labelMedium)
                        Text(
                            data.translationPlain,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.secondary,
                        )
                    }
                }
                OutlinedTextField(
                    value = lrcText,
                    onValueChange = { lrcText = it },
                    label = { Text("Вставить LRC для разбора") },
                    minLines = 2,
                    maxLines = 4,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedButton(
                    onClick = {
                        if (lrcText.isBlank()) return@OutlinedButton
                        scope.launch {
                            core.lyricsParseLrcJson(lrcText).fold(
                                onSuccess = {
                                    lrcLines = parseSyncedLines(it)
                                    onMessage("LRC строк: ${lrcLines.size}")
                                },
                                onFailure = { onMessage(it.message ?: "LRC parse failed") },
                            )
                        }
                    },
                    enabled = lrcText.isNotBlank(),
                    modifier = Modifier.fillMaxWidth(),
                ) { Text("Разобрать LRC") }
                lrcLines.take(40).forEach { line ->
                    Text(
                        "${formatLyricTimestamp(line.timestampMs)}  ${line.text}",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }

    playlistDialogTrack?.let { track ->
        AddToPlaylistDialog(
            track = track,
            playlists = playlists,
            onDismiss = { playlistDialogTrack = null },
            onMessage = onMessage,
            onChanged = { refreshPlaylists() },
        )
    }
}

private fun playlistTrackRecord(track: PlaylistTrackRecord): TrackRecord =
    TrackRecord(
        id = track.id,
        title = track.title,
        artists = track.artists,
        album = track.album,
        durationMs = track.durationMs,
        localPath = track.localPath,
        sourceHints =
            track.youtubeId
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?.let { mapOf("youtube" to it) }
                .orEmpty(),
    )

@Composable
private fun AddToPlaylistDialog(
    track: TrackRecord,
    playlists: List<PlaylistRecord>,
    onDismiss: () -> Unit,
    onMessage: (String) -> Unit,
    onChanged: () -> Unit,
) {
    val context = LocalContext.current
    val db = remember { OmniDatabase.get(context) }
    var newName by rememberSaveable { mutableStateOf("") }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Добавить в плейлист") },
        text = {
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    track.title,
                    style = MaterialTheme.typography.titleSmall,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (playlists.isEmpty()) {
                    Text(
                        "Плейлистов пока нет — создайте новый",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                playlists.forEach { playlist ->
                    TextButton(
                        onClick = {
                            val added =
                                runCatching { db.addTrackToPlaylist(playlist.id, track) }.getOrDefault(false)
                            onMessage(
                                if (added) {
                                    "Добавлено в «${playlist.name}»"
                                } else {
                                    "Трек уже есть в «${playlist.name}»"
                                },
                            )
                            onChanged()
                            onDismiss()
                        },
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(
                            "${playlist.name} (${playlist.trackCount})",
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                HorizontalDivider()
                OutlinedTextField(
                    value = newName,
                    onValueChange = { newName = it },
                    label = { Text("Новый плейлист") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                Button(
                    enabled = newName.isNotBlank(),
                    onClick = {
                        val name = newName.trim()
                        val added =
                            runCatching {
                                val id = db.createPlaylist(name)
                                db.addTrackToPlaylist(id, track)
                            }.getOrDefault(false)
                        onMessage(
                            if (added) {
                                "Создан плейлист «$name» и добавлен трек"
                            } else {
                                "Не удалось создать плейлист"
                            },
                        )
                        newName = ""
                        onChanged()
                        onDismiss()
                    },
                    modifier = Modifier.fillMaxWidth(),
                ) { Text("Создать и добавить") }
            }
        },
        confirmButton = {},
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Закрыть") }
        },
    )
}

// ---------------------------------------------------------------------------------------------
// Radio tools: recording list / ICY / now-playing log / sleep timer / alarms
// ---------------------------------------------------------------------------------------------

@Composable
internal fun RadioToolsSection(
    core: OmniCore,
    onMessage: (String) -> Unit,
    onPausePlayback: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val db = remember { OmniDatabase.get(context) }

    var icyRaw by rememberSaveable { mutableStateOf("") }
    var icyStation by rememberSaveable { mutableStateOf("") }
    var nowPlaying by remember { mutableStateOf<List<NowPlayingRecord>>(emptyList()) }
    var recordings by remember { mutableStateOf<List<RadioRecordingRecord>>(emptyList()) }

    var sleepMinutes by rememberSaveable { mutableStateOf("30") }
    var sleepJob by remember { mutableStateOf<Job?>(null) }
    var sleepStatus by remember { mutableStateOf<String?>(null) }

    var alarms by remember { mutableStateOf<List<AlarmRecord>>(emptyList()) }
    var alarmLabel by rememberSaveable { mutableStateOf("") }
    var alarmHour by rememberSaveable { mutableStateOf("7") }
    var alarmMinute by rememberSaveable { mutableStateOf("0") }
    var alarmDaysMask by rememberSaveable { mutableStateOf(127) }
    var alarmSourceType by rememberSaveable { mutableStateOf("wave") }
    var alarmSourceRef by rememberSaveable { mutableStateOf("") }

    fun refresh() {
        nowPlaying = runCatching { db.latestNowPlaying(30) }.getOrDefault(emptyList())
        recordings = runCatching { db.listRadioRecordings(20) }.getOrDefault(emptyList())
        alarms = runCatching { db.listAlarms() }.getOrDefault(emptyList())
    }

    LaunchedEffect(Unit) { refresh() }
    DisposableEffect(Unit) {
        onDispose { sleepJob?.cancel() }
    }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        HorizontalDivider()
        Text("Радиоинструменты и таймеры", style = MaterialTheme.typography.titleMedium)

        // Sleep timer
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            OutlinedTextField(
                value = sleepMinutes,
                onValueChange = { sleepMinutes = it.filter { ch -> ch.isDigit() } },
                label = { Text("Сон, мин") },
                singleLine = true,
                modifier = Modifier.weight(1f),
            )
            Button(
                onClick = {
                    val minutes = sleepMinutes.toLongOrNull()?.coerceIn(1L, 600L) ?: return@Button
                    sleepJob?.cancel()
                    sleepJob =
                        scope.launch {
                            sleepStatus = "Таймер сна: $minutes мин"
                            delay(minutes * 60_000L)
                            onPausePlayback()
                            sleepStatus = "Таймер сна сработал: воспроизведение остановлено"
                            sleepJob = null
                        }
                    onMessage("Таймер сна установлен на $minutes мин")
                },
            ) { Text("Старт") }
            OutlinedButton(
                onClick = {
                    sleepJob?.cancel()
                    sleepJob = null
                    sleepStatus = "Таймер сна отменён"
                },
                enabled = sleepJob != null,
            ) { Text("Стоп") }
        }
        sleepStatus?.let { Text(it, style = MaterialTheme.typography.bodySmall) }

        // Alarms
        Text("Будильники", style = MaterialTheme.typography.titleSmall)
        alarms.forEach { alarm ->
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                val days = formatAlarmDays(alarm.daysMask)
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        String.format(Locale.US, "%02d:%02d", alarm.hour, alarm.minute) +
                            "  ${alarm.label} (${alarm.sourceType})" + if (alarm.enabled) "" else " · выкл",
                        style = MaterialTheme.typography.bodySmall,
                    )
                    Text(
                        "$days" + (alarm.sourceRef?.let { " · $it" } ?: "") +
                            (alarm.lastFiredDate?.let { " · сработал $it" } ?: ""),
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                TextButton(onClick = {
                    val updated = alarm.copy(enabled = !alarm.enabled)
                    runCatching { db.upsertAlarm(updated) }
                    if (updated.enabled) {
                        AlarmScheduler.schedule(context, updated)
                    } else {
                        AlarmScheduler.cancel(context, updated.id)
                    }
                    refresh()
                }) { Text(if (alarm.enabled) "Выкл" else "Вкл") }
                TextButton(onClick = {
                    runCatching { db.deleteAlarm(alarm.id) }
                    AlarmScheduler.cancel(context, alarm.id)
                    refresh()
                }) { Text("Удалить") }
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            NumberField("Час", alarmHour, { alarmHour = it }, Modifier.weight(1f))
            NumberField("Мин", alarmMinute, { alarmMinute = it }, Modifier.weight(1f))
        }
        OutlinedTextField(
            value = alarmLabel,
            onValueChange = { alarmLabel = it },
            label = { Text("Название будильника") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        Row(
            modifier = Modifier.horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            val dayLabels = listOf("Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс")
            dayLabels.forEachIndexed { index, label ->
                val active = alarmDaysMask and (1 shl index) != 0
                if (active) {
                    Button(onClick = { alarmDaysMask = alarmDaysMask xor (1 shl index) }) { Text(label) }
                } else {
                    OutlinedButton(onClick = { alarmDaysMask = alarmDaysMask or (1 shl index) }) { Text(label) }
                }
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf("wave", "track", "radio", "playlist").forEach { type ->
                if (alarmSourceType == type) {
                    Button(onClick = {}) { Text(type) }
                } else {
                    OutlinedButton(onClick = { alarmSourceType = type }) { Text(type) }
                }
            }
        }
        OutlinedTextField(
            value = alarmSourceRef,
            onValueChange = { alarmSourceRef = it },
            label = { Text("Источник (путь к файлу / id станции)") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedButton(
            onClick = {
                val hour = alarmHour.toIntOrNull()?.coerceIn(0, 23) ?: return@OutlinedButton
                val minute = alarmMinute.toIntOrNull()?.coerceIn(0, 59) ?: return@OutlinedButton
                if (alarmDaysMask == 0) {
                    onMessage("Выберите хотя бы один день")
                    return@OutlinedButton
                }
                val alarm =
                    AlarmRecord(
                        id =
                            java.util.UUID
                                .randomUUID()
                                .toString(),
                        label = alarmLabel.trim().ifEmpty { "Будильник" },
                        hour = hour,
                        minute = minute,
                        daysMask = alarmDaysMask,
                        sourceType = alarmSourceType,
                        sourceRef = alarmSourceRef.trim().takeIf { it.isNotEmpty() },
                        fadeSeconds = 60,
                        enabled = true,
                        lastFiredDate = null,
                    )
                db.upsertAlarm(alarm)
                val scheduled = AlarmScheduler.schedule(context, alarm)
                when {
                    !scheduled -> onMessage("Не удалось запланировать будильник")
                    !AlarmScheduler.canScheduleExactAlarms(context) -> {
                        onMessage(context.getString(R.string.alarm_exact_alarm_permission_hint))
                        // SCHEDULE_EXACT_ALARM is a special access granted on a settings screen.
                        runCatching {
                            context.startActivity(
                                Intent("android.settings.REQUEST_SCHEDULE_EXACT_ALARM")
                                    .setData(Uri.parse("package:${context.packageName}"))
                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                            )
                        }
                    }
                    else -> onMessage("Будильник сохранён")
                }
                alarmLabel = ""
                alarmSourceRef = ""
                refresh()
            },
            modifier = Modifier.fillMaxWidth(),
        ) { Text("Сохранить будильник") }

        // ICY + now-playing log
        HorizontalDivider()
        Text("ICY-метаданные и журнал now-playing", style = MaterialTheme.typography.titleSmall)
        OutlinedTextField(
            value = icyRaw,
            onValueChange = { icyRaw = it },
            label = { Text("Сырые ICY-заголовки/метаданные") },
            minLines = 2,
            maxLines = 4,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = icyStation,
            onValueChange = { icyStation = it },
            label = { Text("Станция (необязательно)") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedButton(
            onClick = {
                if (icyRaw.isBlank()) return@OutlinedButton
                scope.launch {
                    core.radioParseIcyJson(icyRaw, icyStation.trim().takeIf { it.isNotEmpty() }).fold(
                        onSuccess = { raw ->
                            val event = parseIcyEvent(raw)
                            val title = event?.track?.takeIf { it.isNotBlank() } ?: event?.rawTitle.orEmpty()
                            if (title.isNotBlank()) {
                                val metadata =
                                    JSONObject()
                                        .apply {
                                            put("rawTitle", event?.rawTitle.orEmpty())
                                            put("station", icyStation.trim())
                                        }.toString()
                                withContext(Dispatchers.IO) {
                                    db.recordNowPlaying(title, event?.artist, metadata)
                                }
                                onMessage("ICY: $title" + (event?.artist?.let { " — $it" } ?: ""))
                            } else {
                                onMessage("ICY: метаданные не распознаны")
                            }
                            icyRaw = ""
                            refresh()
                        },
                        onFailure = { onMessage(it.message ?: "ICY parse failed") },
                    )
                }
            },
            enabled = icyRaw.isNotBlank(),
            modifier = Modifier.fillMaxWidth(),
        ) { Text("Разобрать ICY и записать") }
        if (nowPlaying.isEmpty()) {
            Text(
                "Журнал now-playing пуст",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        nowPlaying.take(10).forEach { entry ->
            Text(
                "${entry.title}" + (entry.artist?.let { " — $it" } ?: "") + " · ${entry.source}",
                style = MaterialTheme.typography.bodySmall,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }

        // Radio recordings
        HorizontalDivider()
        Text("Записи радио (${recordings.size})", style = MaterialTheme.typography.titleSmall)
        if (recordings.isEmpty()) {
            Text(
                "Записей пока нет. Запустите запись кнопкой «Запись» в списке станций.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        recordings.take(10).forEach { rec ->
            Text(
                "${rec.stationId} · ${formatBytes(rec.sizeBytes)} · ${rec.path}",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
        OutlinedButton(
            onClick = { refresh() },
            modifier = Modifier.fillMaxWidth(),
        ) { Text("Обновить журналы") }
    }
}

private fun formatAlarmDays(mask: Int): String {
    val labels = listOf("Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс")
    return labels.filterIndexed { index, _ -> mask and (1 shl index) != 0 }.joinToString(" ")
}

// ---------------------------------------------------------------------------------------------
// Tags / analysis / QR tools
// ---------------------------------------------------------------------------------------------

@Composable
internal fun TagsToolsSection(
    core: OmniCore,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var path by rememberSaveable { mutableStateOf("") }
    var tagsJson by remember { mutableStateOf("") }
    var features by remember { mutableStateOf<TrackFeaturesData?>(null) }
    var qrText by rememberSaveable { mutableStateOf("") }
    var qrMatrix by remember { mutableStateOf<QrMatrixData?>(null) }
    var tagsBusy by remember { mutableStateOf(false) }
    var acoustidText by remember { mutableStateOf<String?>(null) }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        HorizontalDivider()
        Text("Теги, анализ и QR", style = MaterialTheme.typography.titleMedium)
        OutlinedTextField(
            value = path,
            onValueChange = { path = it },
            label = { Text("Путь к аудиофайлу") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(
                onClick = {
                    if (path.isBlank() || tagsBusy) return@OutlinedButton
                    tagsBusy = true
                    scope.launch {
                        core.tagsReadJson(path.trim()).fold(
                            onSuccess = { tagsJson = it },
                            onFailure = { onMessage(it.message ?: "tags read failed") },
                        )
                        tagsBusy = false
                    }
                },
                enabled = path.isNotBlank() && !tagsBusy,
                modifier = Modifier.weight(1f),
            ) { Text("Прочитать теги") }
            OutlinedButton(
                onClick = {
                    if (path.isBlank() || tagsBusy) return@OutlinedButton
                    tagsBusy = true
                    scope.launch {
                        core.analyzeTrackFile(path.trim()).fold(
                            onSuccess = { features = parseTrackFeatures(it) },
                            onFailure = { onMessage(it.message ?: "analysis failed") },
                        )
                        tagsBusy = false
                    }
                },
                enabled = path.isNotBlank() && !tagsBusy,
                modifier = Modifier.weight(1f),
            ) { Text("Анализ BPM") }
        }
        if (tagsJson.isNotBlank()) {
            OutlinedTextField(
                value = tagsJson,
                onValueChange = { tagsJson = it },
                label = { Text("Теги JSON (можно редактировать)") },
                minLines = 3,
                maxLines = 6,
                modifier = Modifier.fillMaxWidth(),
            )
            Button(
                onClick = {
                    if (path.isBlank() || tagsJson.isBlank()) return@Button
                    scope.launch {
                        core.tagsWriteJson(path.trim(), tagsJson).fold(
                            onSuccess = {
                                tagsJson = it
                                onMessage("Теги записаны")
                            },
                            onFailure = { onMessage(it.message ?: "tags write failed") },
                        )
                    }
                },
                modifier = Modifier.fillMaxWidth(),
            ) { Text("Записать теги") }
        }
        features?.let { f ->
            Text(
                "BPM: ${f.bpm?.let { String.format(Locale.US, "%.1f", it) } ?: "—"} · " +
                    "Camelot: ${f.camelot ?: "—"} · Energy: ${f.energy?.let {
                        String.format(
                            Locale.US,
                            "%.2f",
                            it,
                        )
                    } ?: "—"}",
                style = MaterialTheme.typography.bodySmall,
            )
        }
        OutlinedButton(
            onClick = {
                if (path.isBlank() || tagsBusy) return@OutlinedButton
                tagsBusy = true
                acoustidText = null
                scope.launch {
                    core.radioFpcalcJson(path.trim()).fold(
                        onSuccess = { fpRaw ->
                            val fp = runCatching { JSONObject(fpRaw) }.getOrNull()
                            val fingerprint = fp?.optString("fingerprint").orEmpty()
                            val duration = fp?.optInt("duration", 0) ?: 0
                            if (fingerprint.isBlank() || duration <= 0) {
                                onMessage("fpcalc не вернул отпечаток")
                            } else {
                                core
                                    .acoustidLookupJson(
                                        fingerprint = fingerprint,
                                        durationS = duration.toUInt(),
                                        clientKey = TrackerSecrets.acoustidKey(context),
                                    ).fold(
                                        onSuccess = { raw ->
                                            val matches = runCatching { JSONArray(raw) }.getOrNull()
                                            val best = matches?.optJSONObject(0)
                                            if (best == null) {
                                                onMessage("AcoustID: совпадений нет")
                                            } else {
                                                val artists =
                                                    best
                                                        .optJSONArray("artists")
                                                        ?.let { array ->
                                                            (0 until array.length())
                                                                .mapNotNull {
                                                                    array.optString(it).takeIf { value ->
                                                                        value.isNotBlank()
                                                                    }
                                                                }.joinToString(", ")
                                                        }.orEmpty()
                                                val label =
                                                    listOf(best.optString("title"), artists)
                                                        .filter { it.isNotBlank() }
                                                        .joinToString(" — ")
                                                acoustidText = label.ifBlank { best.toString() }
                                                onMessage("AcoustID: $label")
                                            }
                                        },
                                        onFailure = { onMessage(it.message ?: "AcoustID ошибка") },
                                    )
                            }
                        },
                        onFailure = { onMessage(it.message ?: "fpcalc ошибка") },
                    )
                    tagsBusy = false
                }
            },
            enabled = path.isNotBlank() && !tagsBusy,
            modifier = Modifier.fillMaxWidth(),
        ) { Text("Распознать по AcoustID") }
        acoustidText?.let {
            Text(it, style = MaterialTheme.typography.bodySmall)
        }
        HorizontalDivider()
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            OutlinedTextField(
                value = qrText,
                onValueChange = { qrText = it },
                label = { Text("Текст для QR") },
                singleLine = true,
                modifier = Modifier.weight(1f),
            )
            Button(
                onClick = {
                    if (qrText.isBlank()) return@Button
                    scope.launch {
                        core.qrEncodeJson(qrText).fold(
                            onSuccess = { qrMatrix = parseQrMatrix(it) },
                            onFailure = { onMessage(it.message ?: "QR encode failed") },
                        )
                    }
                },
                enabled = qrText.isNotBlank(),
            ) { Text("QR") }
        }
        qrMatrix?.let { matrix ->
            QrPreview(matrix)
            Text(
                "QR: ${matrix.size}×${matrix.size} (модулей ${matrix.modules.size})",
                style = MaterialTheme.typography.labelSmall,
            )
        }
    }
}

@Composable
private fun QrPreview(matrix: QrMatrixData) {
    // Simple textual preview keeps the native client free of bitmap decoding dependencies.
    val step = (matrix.size / 21).coerceAtLeast(1)
    val rows = (0 until matrix.size step step).take(48)
    Column(
        modifier =
            Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
    ) {
        rows.forEach { y ->
            val line =
                buildString {
                    for (x in 0 until matrix.size step step) {
                        append(if (matrix.isDark(x, y)) "██" else "  ")
                    }
                }
            Text(
                text = line,
                style = MaterialTheme.typography.labelSmall,
                fontFamily = FontFamily.Monospace,
                color = Color(0xFFE6EDF3),
                modifier = Modifier.padding(0.dp),
            )
        }
    }
}

@Composable
internal fun ScreenErrorText(text: String) {
    Text(
        text = text,
        color = MaterialTheme.colorScheme.error,
        style = MaterialTheme.typography.bodySmall,
    )
}

@Composable
internal fun ThemeSettingsSection() {
    val context = LocalContext.current
    NativeThemeState.ensure(context)
    val prefs = NativeThemeState.current
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("Оформление", style = MaterialTheme.typography.titleMedium)
        Text(
            "Тема AMOLED / Dark / Light / System и акцентный цвет Material 3 (без GMS).",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Row(
            modifier = Modifier.horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            for (mode in listOf(
                "amoled" to "AMOLED",
                "dark" to "Тёмная",
                "light" to "Светлая",
                "system" to "Системная",
            )) {
                if (prefs.mode == mode.first) {
                    Button(onClick = {}) { Text(mode.second) }
                } else {
                    OutlinedButton(
                        onClick = { NativeThemeState.update(context, prefs.copy(mode = mode.first)) },
                    ) { Text(mode.second) }
                }
            }
        }
        Row(
            modifier = Modifier.horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            for (
            accent in
            listOf(
                "cyan" to "Голубой",
                "violet" to "Фиолетовый",
                "amber" to "Янтарный",
                "rose" to "Розовый",
                "emerald" to "Изумрудный",
            )
            ) {
                if (prefs.accent == accent.first) {
                    Button(onClick = {}) { Text(accent.second) }
                } else {
                    OutlinedButton(
                        onClick = { NativeThemeState.update(context, prefs.copy(accent = accent.first)) },
                    ) { Text(accent.second) }
                }
            }
        }
    }
}

@Composable
internal fun TrackerSettingsSection(
    core: OmniCore,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var prefs by remember { mutableStateOf(TrackerPrefs.load(context)) }
    var lastfmKey by remember {
        mutableStateOf(
            SecureSecretStore.get(context, TrackerSecrets.LASTFM_API_KEY)?.takeIf { it.isNotBlank() }
                ?: PublicKeys.LASTFM_API_KEY,
        )
    }
    var lastfmSecret by remember {
        mutableStateOf(
            SecureSecretStore.get(context, TrackerSecrets.LASTFM_API_SECRET)?.takeIf { it.isNotBlank() }
                ?: PublicKeys.LASTFM_API_SECRET,
        )
    }
    var lastfmUser by remember {
        mutableStateOf(SecureSecretStore.get(context, TrackerSecrets.LASTFM_USERNAME) ?: "")
    }
    var lastfmPassword by remember { mutableStateOf("") }
    var lastfmStatus by remember {
        mutableStateOf(SecureSecretStore.get(context, TrackerSecrets.LASTFM_USERNAME) ?: "не настроен")
    }
    var listenbrainzToken by remember {
        mutableStateOf(SecureSecretStore.get(context, TrackerSecrets.LISTENBRAINZ_TOKEN) ?: "")
    }
    var listenbrainzStatus by remember {
        mutableStateOf(
            SecureSecretStore.get(context, TrackerSecrets.LISTENBRAINZ_USER) ?: "не настроен",
        )
    }
    var acoustidKey by remember {
        mutableStateOf(
            SecureSecretStore.get(context, TrackerSecrets.ACOUSTID_APPLICATION_KEY)?.takeIf { it.isNotBlank() }
                ?: PublicKeys.ACOUSTID_APPLICATION_KEY,
        )
    }
    var pending by remember { mutableStateOf(0) }
    var busy by remember { mutableStateOf(false) }
    var rulesJson by remember { mutableStateOf(TrackerPrefs.load(context).rulesJson) }

    fun refreshPending() {
        pending = runCatching { OmniDatabase.get(context).offlineQueueCount() }.getOrDefault(0)
    }

    LaunchedEffect(Unit) { refreshPending() }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("Скробблинг: Last.fm и ListenBrainz", style = MaterialTheme.typography.titleMedium)
        Text(
            "Секреты хранятся в Android Keystore (SecureSecretStore); ошибки сети уходят в offline_action_queue.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(
                onClick = {
                    prefs = prefs.copy(scrobbleEnabled = !prefs.scrobbleEnabled)
                    TrackerPrefs.save(context, prefs)
                },
            ) { Text(if (prefs.scrobbleEnabled) "Скробблинг: вкл" else "Скробблинг: выкл") }
            OutlinedButton(
                onClick = {
                    PlaybackService.requestTrackerFlush()
                    refreshPending()
                    onMessage("Очередь скробблинга отправляется")
                },
            ) { Text("Отправить очередь ($pending)") }
        }
        OutlinedTextField(
            value = rulesJson,
            onValueChange = {
                rulesJson = it
                prefs = prefs.copy(rulesJson = it)
                TrackerPrefs.save(context, prefs)
            },
            label = { Text("Правила метаданных (JSON regex)") },
            modifier = Modifier.fillMaxWidth(),
        )
        Text("Last.fm: $lastfmStatus", style = MaterialTheme.typography.labelMedium)
        OutlinedTextField(
            value = lastfmKey,
            onValueChange = { lastfmKey = it },
            label = { Text("Last.fm API key (встроенный публичный ключ)") },
            supportingText = { Text("Можно оставить встроенный ключ или указать свой") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = lastfmSecret,
            onValueChange = { lastfmSecret = it },
            label = { Text("Last.fm shared secret (встроенный публичный)") },
            supportingText = { Text("Для входа достаточно логина и пароля: ключи уже встроены") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = lastfmUser,
            onValueChange = { lastfmUser = it },
            label = { Text("Last.fm логин") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = lastfmPassword,
            onValueChange = { lastfmPassword = it },
            label = { Text("Last.fm пароль (для входа)") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(
                enabled = !busy,
                onClick = {
                    busy = true
                    scope.launch {
                        val effectiveKey = lastfmKey.trim().ifEmpty { PublicKeys.LASTFM_API_KEY }
                        val effectiveSecret = lastfmSecret.trim().ifEmpty { PublicKeys.LASTFM_API_SECRET }
                        core.lastfmAuth(effectiveKey, effectiveSecret, lastfmUser.trim(), lastfmPassword).fold(
                            onSuccess = { session ->
                                val keyOverride =
                                    PublicKeys.storedOverride(effectiveKey, PublicKeys.LASTFM_API_KEY)
                                val secretOverride =
                                    PublicKeys.storedOverride(effectiveSecret, PublicKeys.LASTFM_API_SECRET)
                                if (keyOverride == null) {
                                    SecureSecretStore.remove(context, TrackerSecrets.LASTFM_API_KEY)
                                } else {
                                    SecureSecretStore.put(context, TrackerSecrets.LASTFM_API_KEY, keyOverride)
                                }
                                if (secretOverride == null) {
                                    SecureSecretStore.remove(context, TrackerSecrets.LASTFM_API_SECRET)
                                } else {
                                    SecureSecretStore.put(context, TrackerSecrets.LASTFM_API_SECRET, secretOverride)
                                }
                                SecureSecretStore.put(context, TrackerSecrets.LASTFM_SESSION_KEY, session)
                                SecureSecretStore.put(context, TrackerSecrets.LASTFM_USERNAME, lastfmUser.trim())
                                prefs = prefs.copy(lastfmEnabled = true)
                                TrackerPrefs.save(context, prefs)
                                lastfmStatus = "подключён: ${lastfmUser.trim()}"
                                lastfmPassword = ""
                                onMessage("Last.fm подключён")
                            },
                            onFailure = { onMessage(it.message ?: "Last.fm ошибка") },
                        )
                        busy = false
                    }
                },
            ) { Text("Войти в Last.fm") }
            OutlinedButton(
                onClick = {
                    listOf(
                        TrackerSecrets.LASTFM_API_KEY,
                        TrackerSecrets.LASTFM_API_SECRET,
                        TrackerSecrets.LASTFM_SESSION_KEY,
                        TrackerSecrets.LASTFM_USERNAME,
                    ).forEach { SecureSecretStore.remove(context, it) }
                    prefs = prefs.copy(lastfmEnabled = false)
                    TrackerPrefs.save(context, prefs)
                    lastfmStatus = "не настроен"
                },
            ) { Text("Отключить Last.fm") }
        }
        HorizontalDivider()
        Text("ListenBrainz: $listenbrainzStatus", style = MaterialTheme.typography.labelMedium)
        OutlinedTextField(
            value = listenbrainzToken,
            onValueChange = { listenbrainzToken = it },
            label = { Text("ListenBrainz user token") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(
                enabled = !busy,
                onClick = {
                    busy = true
                    scope.launch {
                        core.listenbrainzValidateToken(listenbrainzToken.trim()).fold(
                            onSuccess = { username ->
                                SecureSecretStore.put(
                                    context,
                                    TrackerSecrets.LISTENBRAINZ_TOKEN,
                                    listenbrainzToken.trim(),
                                )
                                SecureSecretStore.put(context, TrackerSecrets.LISTENBRAINZ_USER, username)
                                prefs = prefs.copy(listenbrainzEnabled = true)
                                TrackerPrefs.save(context, prefs)
                                listenbrainzStatus = "подключён: $username"
                                onMessage("ListenBrainz подключён")
                            },
                            onFailure = { onMessage(it.message ?: "ListenBrainz ошибка") },
                        )
                        busy = false
                    }
                },
            ) { Text("Подключить ListenBrainz") }
            OutlinedButton(
                onClick = {
                    SecureSecretStore.remove(context, TrackerSecrets.LISTENBRAINZ_TOKEN)
                    SecureSecretStore.remove(context, TrackerSecrets.LISTENBRAINZ_USER)
                    prefs = prefs.copy(listenbrainzEnabled = false)
                    TrackerPrefs.save(context, prefs)
                    listenbrainzStatus = "не настроен"
                },
            ) { Text("Отключить ListenBrainz") }
        }
        HorizontalDivider()
        Text("AcoustID", style = MaterialTheme.typography.labelMedium)
        OutlinedTextField(
            value = acoustidKey,
            onValueChange = { acoustidKey = it },
            label = { Text("AcoustID application key") },
            supportingText = {
                Text("Встроенный публичный ключ: ${PublicKeys.ACOUSTID_APPLICATION_KEY}; свой ключ можно ввести")
            },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedButton(
            onClick = {
                val override = PublicKeys.storedOverride(acoustidKey, PublicKeys.ACOUSTID_APPLICATION_KEY)
                if (override == null) {
                    SecureSecretStore.remove(context, TrackerSecrets.ACOUSTID_APPLICATION_KEY)
                    acoustidKey = PublicKeys.ACOUSTID_APPLICATION_KEY
                    onMessage("Используется встроенный публичный ключ AcoustID")
                } else {
                    SecureSecretStore.put(context, TrackerSecrets.ACOUSTID_APPLICATION_KEY, override)
                    acoustidKey = override
                    onMessage("Ключ AcoustID сохранён в SecureSecretStore")
                }
            },
        ) { Text("Сохранить ключ AcoustID") }
    }
}

@Composable
internal fun PodcastsSection(
    core: OmniCore,
    controller: MediaController?,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var query by rememberSaveable { mutableStateOf("") }
    var shows by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var subscriptions by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var feed by remember { mutableStateOf<JSONObject?>(null) }
    var episodes by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var episodeStates by remember { mutableStateOf<Map<String, JSONObject>>(emptyMap()) }
    var busy by remember { mutableStateOf(false) }
    var opmlInput by rememberSaveable { mutableStateOf("") }
    var opmlExport by rememberSaveable { mutableStateOf("") }
    var opmlBusy by remember { mutableStateOf(false) }

    fun refreshSubscriptions() {
        subscriptions = runCatching { OmniDatabase.get(context).listPodcastSubscriptions() }.getOrDefault(emptyList())
    }

    fun openFeed(feedUrl: String) {
        busy = true
        scope.launch {
            core.podcastFetchFeedJson(feedUrl).fold(
                onSuccess = { json ->
                    val parsed = runCatching { JSONObject(json) }.getOrNull()
                    feed = parsed
                    episodes =
                        parsed?.optJSONArray("episodes")?.let { array ->
                            (0 until array.length()).mapNotNull { index -> array.optJSONObject(index) }
                        } ?: emptyList()
                    episodeStates =
                        runCatching { OmniDatabase.get(context).podcastEpisodeStates(feedUrl) }
                            .getOrDefault(emptyMap())
                },
                onFailure = { onMessage(it.message ?: "Лента подкаста недоступна") },
            )
            busy = false
        }
    }

    LaunchedEffect(Unit) { refreshSubscriptions() }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("Подкасты и аудиокниги", style = MaterialTheme.typography.titleMedium)
        Text(
            "Поиск через iTunes Search API и RSS/Atom-ленты. URL эпизодов не сохраняется в БД.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            OutlinedButton(
                enabled = !opmlBusy && subscriptions.isNotEmpty(),
                onClick = {
                    if (opmlBusy) return@OutlinedButton
                    opmlBusy = true
                    scope.launch {
                        val showsJson = buildPodcastShowsJson(subscriptions)
                        core.podcastExportOpml(showsJson).fold(
                            onSuccess = { xml ->
                                opmlExport = xml
                                onMessage("OPML готов: подписок ${subscriptions.size}")
                            },
                            onFailure = { onMessage(it.message ?: "Экспорт OPML не удался") },
                        )
                        opmlBusy = false
                    }
                },
            ) { Text("Экспорт OPML") }
        }
        OutlinedTextField(
            value = opmlInput,
            onValueChange = { opmlInput = it },
            label = { Text("Вставить OPML (.opml / .xml)") },
            minLines = 2,
            maxLines = 5,
            enabled = !opmlBusy,
            modifier = Modifier.fillMaxWidth(),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            OutlinedButton(
                enabled = !opmlBusy && opmlInput.isNotBlank(),
                onClick = {
                    if (opmlBusy) return@OutlinedButton
                    opmlBusy = true
                    scope.launch {
                        core.podcastParseOpmlJson(opmlInput).fold(
                            onSuccess = { json ->
                                val array = runCatching { JSONArray(json) }.getOrNull()
                                var imported = 0
                                if (array != null) {
                                    val db = OmniDatabase.get(context)
                                    for (i in 0 until array.length()) {
                                        val show = array.optJSONObject(i) ?: continue
                                        val feedUrl = show.optString("feed_url").trim()
                                        if (feedUrl.isEmpty()) continue
                                        val title = show.optString("title").trim().ifEmpty { feedUrl }
                                        runCatching {
                                            db.savePodcastSubscription(
                                                feedUrl = feedUrl,
                                                title = title,
                                                author = show.optString("author").trim(),
                                                artworkUrl =
                                                    show
                                                        .optString(
                                                            "artwork_url",
                                                        ).trim()
                                                        .takeIf { it.isNotEmpty() },
                                                description = show.optString("description"),
                                            )
                                        }.onSuccess { imported += 1 }
                                    }
                                }
                                refreshSubscriptions()
                                opmlInput = ""
                                onMessage("Импортировано подписок: $imported")
                            },
                            onFailure = { onMessage(it.message ?: "Импорт OPML не удался") },
                        )
                        opmlBusy = false
                    }
                },
            ) { Text("Импорт OPML") }
        }
        if (opmlExport.isNotBlank()) {
            OutlinedTextField(
                value = opmlExport,
                onValueChange = { opmlExport = it },
                label = { Text("Экспортированный OPML (можно скопировать)") },
                minLines = 3,
                maxLines = 8,
                modifier = Modifier.fillMaxWidth(),
            )
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            OutlinedTextField(
                value = query,
                onValueChange = { query = it },
                label = { Text("Название подкаста") },
                singleLine = true,
                modifier = Modifier.weight(1f),
            )
            Button(
                enabled = !busy && query.isNotBlank(),
                onClick = {
                    busy = true
                    scope.launch {
                        core.podcastSearchJson(query.trim()).fold(
                            onSuccess = { json ->
                                shows =
                                    runCatching { JSONArray(json) }.getOrNull()?.let { array ->
                                        (0 until array.length()).mapNotNull { index -> array.optJSONObject(index) }
                                    } ?: emptyList()
                                if (shows.isEmpty()) onMessage("Подкасты не найдены")
                            },
                            onFailure = { onMessage(it.message ?: "Поиск подкастов не удался") },
                        )
                        busy = false
                    }
                },
            ) { Text("Найти") }
        }
        if (busy) CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
        shows.forEach { show ->
            val showId = show.optString("id")
            val feedUrl = show.optString("feed_url")
            val title = show.optString("title")
            val author = show.optString("author")
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(title, style = MaterialTheme.typography.titleSmall)
                    Text(author, style = MaterialTheme.typography.bodySmall)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(
                            enabled = !busy && feedUrl.isNotBlank(),
                            onClick = { openFeed(feedUrl) },
                        ) { Text("Лента") }
                        OutlinedButton(
                            onClick = {
                                runCatching {
                                    OmniDatabase.get(context).savePodcastSubscription(
                                        feedUrl = feedUrl,
                                        title = title,
                                        author = author,
                                        artworkUrl = show.optString("artwork_url").ifBlank { null },
                                        description = show.optString("description"),
                                    )
                                }
                                refreshSubscriptions()
                                onMessage("Подписка добавлена: $title")
                            },
                        ) { Text("Подписаться") }
                    }
                }
            }
            if (showId.isBlank()) {}
        }
        if (subscriptions.isNotEmpty()) {
            Text("Мои подписки", style = MaterialTheme.typography.labelLarge)
            subscriptions.forEach { sub ->
                val title = sub.optString("title")
                val feedUrl = sub.optString("feed_url")
                Card(modifier = Modifier.fillMaxWidth()) {
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(title, style = MaterialTheme.typography.bodyMedium)
                            Text(sub.optString("author"), style = MaterialTheme.typography.bodySmall)
                        }
                        OutlinedButton(
                            enabled = !busy,
                            onClick = { openFeed(feedUrl) },
                        ) { Text("Открыть") }
                        TextButton(
                            onClick = {
                                runCatching { OmniDatabase.get(context).deletePodcastSubscription(feedUrl) }
                                refreshSubscriptions()
                                if (feed?.optJSONObject("show")?.optString("feed_url") == feedUrl) {
                                    feed = null
                                    episodes = emptyList()
                                }
                            },
                        ) { Text("Удалить") }
                    }
                }
            }
        }
        feed?.optJSONObject("show")?.let { show ->
            val showTitle = show.optString("title")
            val feedUrl = show.optString("feed_url")
            Text(showTitle, style = MaterialTheme.typography.titleMedium)
            Text(show.optString("author"), style = MaterialTheme.typography.bodySmall)
            TextButton(
                onClick = {
                    runCatching {
                        OmniDatabase.get(context).savePodcastSubscription(
                            feedUrl = feedUrl,
                            title = showTitle,
                            author = show.optString("author"),
                            artworkUrl = show.optString("artwork_url").ifBlank { null },
                            description = show.optString("description"),
                        )
                    }
                    refreshSubscriptions()
                    onMessage("Подписка добавлена: $showTitle")
                },
            ) { Text("Подписаться на ленту") }
        }
        if (feed != null && episodes.isEmpty()) {
            Text("В ленте нет эпизодов", style = MaterialTheme.typography.bodySmall)
        }
        val currentFeedUrl = feed?.optJSONObject("show")?.optString("feed_url") ?: ""
        episodes.forEach { episode ->
            val title = episode.optString("title")
            val showTitle = episode.optString("show_title")
            val episodeId = episode.optString("id")
            val audioUrl = episode.optString("audio_url")
            val artworkUrl = episode.optString("artwork_url").ifBlank { null }
            val durationMs = episode.optLong("duration_ms")
            val state = episodeStates[episodeId]
            val played = state?.optBoolean("played", false) == true
            val downloadedPath = state?.optString("downloaded_path")?.ifBlank { null }
            Card(modifier = Modifier.fillMaxWidth()) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            if (played) "✓ $title" else title,
                            style = MaterialTheme.typography.bodyMedium,
                        )
                        val desc = episode.optString("description")
                        if (desc.isNotBlank()) {
                            Text(
                                desc,
                                style = MaterialTheme.typography.bodySmall,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                    TextButton(
                        enabled = !busy && audioUrl.startsWith("http") && downloadedPath == null,
                        onClick = {
                            busy = true
                            scope.launch {
                                val safeId = episodeId.replace(Regex("[^\\w.-]"), "_")
                                val dir = File(context.filesDir, "podcasts").apply { mkdirs() }
                                val dest = File(dir, "$safeId.mp3").absolutePath
                                core.podcastDownloadEpisode(audioUrl, dest).fold(
                                    onSuccess = { bytes ->
                                        runCatching {
                                            OmniDatabase.get(context).savePodcastEpisodeState(
                                                feedUrl = currentFeedUrl,
                                                episodeId = episodeId,
                                                downloadedPath = dest,
                                            )
                                            episodeStates =
                                                OmniDatabase.get(context).podcastEpisodeStates(currentFeedUrl)
                                        }
                                        onMessage("Скачано: $title (${bytes.toLong() / 1024} КБ)")
                                    },
                                    onFailure = { onMessage(it.message ?: "Ошибка скачивания эпизода") },
                                )
                                busy = false
                            }
                        },
                    ) { Text(if (downloadedPath != null) "Скачано" else "Скачать") }
                    TextButton(
                        enabled = !busy && currentFeedUrl.isNotBlank(),
                        onClick = {
                            runCatching {
                                OmniDatabase.get(context).savePodcastEpisodeState(
                                    feedUrl = currentFeedUrl,
                                    episodeId = episodeId,
                                    played = !played,
                                    positionMs = if (!played) 0L else null,
                                )
                                episodeStates = OmniDatabase.get(context).podcastEpisodeStates(currentFeedUrl)
                            }
                        },
                    ) { Text(if (played) "Прослушано" else "Отметить") }
                    TextButton(
                        enabled = controller != null && (audioUrl.startsWith("http") || downloadedPath != null),
                        onClick = {
                            val playUri =
                                downloadedPath?.let { File(it).toURI().toString() } ?: audioUrl
                            val item =
                                MediaItem
                                    .Builder()
                                    .setMediaId("podcast:$episodeId")
                                    .setUri(playUri)
                                    .setMediaMetadata(
                                        MediaMetadata
                                            .Builder()
                                            .setTitle(title)
                                            .setArtist(showTitle)
                                            .setAlbumTitle(showTitle)
                                            .setArtworkUri(artworkUrl?.let { Uri.parse(it) })
                                            .setDurationMs(durationMs.takeIf { it > 0 })
                                            .build(),
                                    ).build()
                            controller?.setMediaItem(item)
                            controller?.prepare()
                            controller?.play()
                            onMessage("Воспроизведение: $title")
                        },
                    ) { Text("Слушать") }
                }
            }
        }
    }
}

@Composable
internal fun SourcesSettingsSection(
    core: OmniCore,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var status by remember { mutableStateOf(SourcesStatus()) }
    var busy by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }
    var webLoginTarget by remember { mutableStateOf<WebLoginTarget?>(null) }

    var deezerArl by remember { mutableStateOf("") }
    var qobuzEmail by rememberSaveable { mutableStateOf("") }
    var qobuzPassword by remember { mutableStateOf("") }
    var qobuzToken by remember { mutableStateOf("") }
    var monoSession by remember { mutableStateOf("") }
    var monoServers by rememberSaveable { mutableStateOf("") }

    suspend fun refreshStatus() {
        core.sourcesStatusJson().fold(
            onSuccess = { raw -> status = parseStatus(raw) },
            onFailure = { errorText = it.message ?: "Статус источников недоступен" },
        )
    }

    suspend fun retryStoredDeezer(force: Boolean) {
        val (mode, socksPort) = core.currentRouteForSources()
        NativeSourcesCodec.restoreDeezerIfStored(
            context = context,
            core = core,
            mode = mode,
            socksPort = socksPort,
            force = force,
        )
        refreshStatus()
    }

    LaunchedEffect(Unit) {
        qobuzEmail =
            runCatching { SecureSecretStore.get(context, SourceSecrets.QOBUZ_EMAIL) }
                .getOrNull()
                .orEmpty()
        monoSession =
            runCatching { SecureSecretStore.get(context, SourceSecrets.MONOCHROME_SESSION) }
                .getOrNull()
                .orEmpty()
        val storedServers =
            runCatching { SecureSecretStore.get(context, SourceSecrets.MONOCHROME_SERVERS) }.getOrNull()
        monoServers = parseStoredServers(storedServers).joinToString("\n")
        refreshStatus()
        // Retry a saved Deezer session once per route if a previous startup restore failed.
        retryStoredDeezer(force = false)
    }

    fun runAction(block: suspend () -> Unit) {
        if (busy) return
        busy = true
        errorText = null
        scope.launch {
            try {
                block()
            } catch (e: CancellationException) {
                throw e
            } catch (t: Throwable) {
                val message = t.message?.takeIf { it.isNotBlank() } ?: "Ошибка источника"
                errorText = message
                onMessage(message)
            } finally {
                busy = false
            }
        }
    }

    fun reportFailure(
        fallback: String,
        error: Throwable,
    ) {
        val message = error.message?.takeIf { it.isNotBlank() } ?: fallback
        errorText = message
        onMessage(message)
    }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        HorizontalDivider()
        Text("Источники полных треков", style = MaterialTheme.typography.titleMedium)
        Text(
            "Deezer ARL, Qobuz, Monochrome и keyless-источники. Секреты хранятся только в " +
                "Android Keystore (SecureSecretStore).",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        if (busy) {
            CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
        }

        // Deezer ARL
        Text("Deezer (полные треки по ARL)", style = MaterialTheme.typography.titleSmall)
        OutlinedTextField(
            value = deezerArl,
            onValueChange = { deezerArl = it },
            label = { Text("ARL cookie") },
            visualTransformation = PasswordVisualTransformation(),
            singleLine = true,
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(
                onClick = {
                    val arl = deezerArl.trim()
                    if (arl.isEmpty()) {
                        errorText = "Укажите ARL cookie Deezer"
                        return@Button
                    }
                    runAction {
                        val (mode, socksPort) = core.currentRouteForSources()
                        core.deezerLogin(arl, mode, socksPort).fold(
                            onSuccess = {
                                SecureSecretStore.put(context, SourceSecrets.DEEZER_ARL, arl)
                                deezerArl = ""
                                refreshStatus()
                                onMessage(deezerStatusLabel(status))
                            },
                            onFailure = { reportFailure("Deezer: ошибка входа", it) },
                        )
                    }
                },
                enabled = !busy && deezerArl.isNotBlank(),
                modifier = Modifier.weight(1f),
            ) { Text("Войти в Deezer") }
            OutlinedButton(
                onClick = {
                    runAction {
                        core.deezerLogout().fold(
                            onSuccess = { raw ->
                                SecureSecretStore.remove(context, SourceSecrets.DEEZER_ARL)
                                deezerArl = ""
                                clearWebLoginCookies()
                                status = parseStatus(raw)
                                onMessage("Deezer: выход выполнен")
                            },
                            onFailure = { reportFailure("Deezer: ошибка выхода", it) },
                        )
                    }
                },
                enabled = !busy && status.deezerLoggedIn,
                modifier = Modifier.weight(1f),
            ) { Text("Выйти") }
        }
        Text(deezerStatusLabel(status), style = MaterialTheme.typography.bodySmall)
        OutlinedButton(
            onClick = { webLoginTarget = WebLoginTarget.DEEZER },
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        ) { Text(stringResource(R.string.web_login_open_deezer)) }

        // Qobuz
        Text("Qobuz (lossless)", style = MaterialTheme.typography.titleSmall)
        OutlinedTextField(
            value = qobuzEmail,
            onValueChange = { qobuzEmail = it },
            label = { Text("Email") },
            singleLine = true,
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = qobuzPassword,
            onValueChange = { qobuzPassword = it },
            label = { Text("Пароль") },
            visualTransformation = PasswordVisualTransformation(),
            singleLine = true,
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = qobuzToken,
            onValueChange = { qobuzToken = it },
            label = { Text("Токен входа (альтернатива паролю)") },
            visualTransformation = PasswordVisualTransformation(),
            singleLine = true,
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        )
        Button(
            onClick = {
                val email = qobuzEmail.trim()
                val password = qobuzPassword.trim()
                if (email.isEmpty() || password.isEmpty()) {
                    errorText = "Укажите email и пароль Qobuz"
                    return@Button
                }
                runAction {
                    val (mode, socksPort) = core.currentRouteForSources()
                    core.qobuzLogin(email, password, mode, socksPort).fold(
                        onSuccess = { raw ->
                            val credentials = parseQobuzCredentials(raw)
                            if (credentials == null) {
                                val message = "Qobuz: некорректный ответ входа"
                                errorText = message
                                onMessage(message)
                            } else {
                                NativeSourcesCodec.persistQobuzCredentials(context, credentials, email)
                                qobuzEmail = credentials.email.ifBlank { email }
                                qobuzPassword = ""
                                refreshStatus()
                                onMessage("Qobuz: вход выполнен")
                            }
                        },
                        onFailure = { reportFailure("Qobuz: ошибка входа", it) },
                    )
                }
            },
            enabled = !busy && qobuzEmail.isNotBlank() && qobuzPassword.isNotBlank(),
            modifier = Modifier.fillMaxWidth(),
        ) { Text("Войти в Qobuz") }
        Button(
            onClick = {
                val token = qobuzToken.trim()
                if (token.isEmpty()) {
                    errorText = "Укажите токен Qobuz"
                    return@Button
                }
                runAction {
                    val (mode, socksPort) = core.currentRouteForSources()
                    core.qobuzLoginToken(token, mode, socksPort).fold(
                        onSuccess = { raw ->
                            val credentials = parseQobuzCredentials(raw)
                            if (credentials == null) {
                                val message = "Qobuz: некорректный ответ входа"
                                errorText = message
                                onMessage(message)
                            } else {
                                NativeSourcesCodec.persistQobuzCredentials(context, credentials, qobuzEmail)
                                qobuzEmail = credentials.email.ifBlank { qobuzEmail.trim() }
                                qobuzToken = ""
                                refreshStatus()
                                onMessage("Qobuz: вход по токену выполнен")
                            }
                        },
                        onFailure = { reportFailure("Qobuz: ошибка входа по токену", it) },
                    )
                }
            },
            enabled = !busy && qobuzToken.isNotBlank(),
            modifier = Modifier.fillMaxWidth(),
        ) { Text("Войти по токену") }
        OutlinedButton(
            onClick = {
                runAction {
                    core.qobuzLogout().fold(
                        onSuccess = { raw ->
                            SourceSecrets.QOBUZ_KEYS.forEach { SecureSecretStore.remove(context, it) }
                            qobuzEmail = ""
                            qobuzPassword = ""
                            qobuzToken = ""
                            clearWebLoginCookies()
                            status = parseStatus(raw)
                            onMessage("Qobuz: выход выполнен")
                        },
                        onFailure = { reportFailure("Qobuz: ошибка выхода", it) },
                    )
                }
            },
            enabled = !busy && status.qobuzConfigured,
            modifier = Modifier.fillMaxWidth(),
        ) { Text("Выйти") }
        Text(qobuzStatusLabel(status), style = MaterialTheme.typography.bodySmall)
        OutlinedButton(
            onClick = { webLoginTarget = WebLoginTarget.QOBUZ },
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        ) { Text(stringResource(R.string.web_login_open_qobuz)) }

        // Monochrome
        Text("Monochrome (FLAC стример + relay-серверы)", style = MaterialTheme.typography.titleSmall)
        OutlinedTextField(
            value = monoSession,
            onValueChange = { monoSession = it },
            label = { Text("Сессия Monochrome") },
            visualTransformation = PasswordVisualTransformation(),
            singleLine = true,
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = monoServers,
            onValueChange = { monoServers = it },
            label = { Text("Relay-серверы (по одному URL в строке)") },
            minLines = 2,
            maxLines = 5,
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        )
        Button(
            onClick = {
                val session = monoSession.trim()
                val serversJson = toServersJson(parseServersText(monoServers))
                runAction {
                    NativeSourcesCodec
                        .configureStoredSources(
                            context = context,
                            core = core,
                            monochromeSession = session,
                            monochromeServersJson = serversJson,
                        ).fold(
                            onSuccess = { sanitized ->
                                if (sanitized.monochromeSession.isEmpty()) {
                                    SecureSecretStore.remove(context, SourceSecrets.MONOCHROME_SESSION)
                                } else {
                                    SecureSecretStore.put(
                                        context,
                                        SourceSecrets.MONOCHROME_SESSION,
                                        sanitized.monochromeSession,
                                    )
                                }
                                SecureSecretStore.put(
                                    context,
                                    SourceSecrets.MONOCHROME_SERVERS,
                                    sanitized.monochromeServersJson,
                                )
                                refreshStatus()
                                monoServers =
                                    parseStoredServers(sanitized.monochromeServersJson)
                                        .joinToString("\n")
                                val suffix =
                                    if (sanitized.warnings.isEmpty()) {
                                        ""
                                    } else {
                                        " · " + sanitized.warnings.joinToString("; ")
                                    }
                                onMessage("Monochrome: настройки сохранены$suffix")
                            },
                            onFailure = { reportFailure("Monochrome: ошибка сохранения", it) },
                        )
                }
            },
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        ) { Text("Сохранить Monochrome") }
        Text(monochromeStatusLabel(status), style = MaterialTheme.typography.bodySmall)

        // Cascade and keyless sources
        Text("Порядок каскада", style = MaterialTheme.typography.titleSmall)
        val cascade = cascadeLabels(status.cascadeOrder)
        Text(
            cascade.joinToString(" → ") { it.second }.ifEmpty { "—" },
            style = MaterialTheme.typography.bodySmall,
        )
        if (cascade.isNotEmpty()) {
            Text(
                "Последний уровень: ${cascade.last().second}",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Text("Keyless-источники", style = MaterialTheme.typography.titleSmall)
        val jiosaavnLine =
            buildString {
                append("JioSaavn: ")
                append(if (status.jiosaavnEnabled) "вкл" else "выкл")
                status.jiosaavnBaseUrl.takeIf { it.isNotBlank() }?.let { append(" · $it") }
            }
        Text(jiosaavnLine, style = MaterialTheme.typography.bodySmall)
        val muzofondLine =
            buildString {
                append("Muzofond: ")
                append(if (status.muzofondEnabled) "вкл" else "выкл")
                status.muzofondBaseUrl.takeIf { it.isNotBlank() }?.let { append(" · $it") }
            }
        Text(muzofondLine, style = MaterialTheme.typography.bodySmall)
        val audiusLine =
            buildString {
                append("Audius: ")
                append(if (status.audiusEnabled) "вкл" else "выкл")
                status.audiusBaseUrl.takeIf { it.isNotBlank() }?.let { append(" · $it") }
            }
        Text(audiusLine, style = MaterialTheme.typography.bodySmall)
        Text(
            "SoundCloud: ${if (status.soundcloudEnabled) "вкл" else "выкл"} · " +
                "Bandcamp: ${if (status.bandcampEnabled) "вкл" else "выкл"} · " +
                "Релеев: ${status.relaysCount} · " +
                "Превью 30 с: ${if (status.previewEnabled) "вкл" else "выкл"}",
            style = MaterialTheme.typography.bodySmall,
        )
        OutlinedButton(
            onClick = { runAction { retryStoredDeezer(force = true) } },
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        ) { Text("Обновить статус") }
        errorText?.let { ScreenErrorText(it) }
    }

    webLoginTarget?.let { target ->
        WebLoginDialog(
            target = target,
            core = core,
            onClose = {
                webLoginTarget = null
                scope.launch {
                    refreshStatus()
                    retryStoredDeezer(force = false)
                }
            },
            onMessage = { message -> onMessage(message) },
        )
    }
}
