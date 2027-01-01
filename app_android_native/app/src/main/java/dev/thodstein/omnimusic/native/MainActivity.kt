@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package dev.thodstein.omnimusic.native

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.DocumentsContract
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CenterAlignedTopAppBar
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.PrimaryScrollableTabRow
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionToken
import dev.thodstein.omnimusic.core.NativeScanReport
import dev.thodstein.omnimusic.core.NativeTrack
import dev.thodstein.omnimusic.core.NativeVpnStatus
import dev.thodstein.omnimusic.core.NativeWavePlan
import dev.thodstein.omnimusic.nativeclient.R
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File

private const val SECRET_VPN_NODES = "vpn.nodes"
private const val SECRET_VPN_SUBSCRIPTION = "vpn.subscription"

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        AppDiagnostics.installCrashHandler(applicationContext)
        LibraryStore.init(applicationContext)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
        )
        setContent {
            OmniMusicTheme {
                NativeApp()
            }
        }
    }

    // Alarm notifications open this activity with the omnimusic://alarm?id=<id> deep link.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
    }
}

internal data class NativeThemePrefs(
    val mode: String = "amoled",
    val accent: String = "cyan",
)

internal object NativeThemeState {
    private const val PREFS = "omnimusic_native_theme"
    private var initialized = false
    var current by mutableStateOf(NativeThemePrefs())

    fun ensure(context: Context) {
        if (initialized) return
        initialized = true
        val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        current =
            NativeThemePrefs(
                mode = prefs.getString("mode", "amoled") ?: "amoled",
                accent = prefs.getString("accent", "cyan") ?: "cyan",
            )
    }

    fun update(
        context: Context,
        value: NativeThemePrefs,
    ) {
        current = value
        context.applicationContext
            .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putString("mode", value.mode)
            .putString("accent", value.accent)
            .apply()
    }
}

internal fun nativeAccentColor(name: String): Color =
    when (name) {
        "violet" -> Color(0xFF7C5CFF)
        "amber" -> Color(0xFFFFB020)
        "rose" -> Color(0xFFFF5C8A)
        "emerald" -> Color(0xFF10B981)
        "cyan" -> Color(0xFF5EEAD4)
        else -> Color(0xFF5EEAD4)
    }

@Composable
private fun OmniMusicTheme(content: @Composable () -> Unit) {
    val context = LocalContext.current
    NativeThemeState.ensure(context)
    val prefs = NativeThemeState.current
    val systemDark = isSystemInDarkTheme()
    val dark =
        when (prefs.mode) {
            "light" -> false
            "system" -> systemDark
            else -> true
        }
    val accent = nativeAccentColor(prefs.accent)
    val scheme =
        if (dark) {
            darkColorScheme(
                primary = accent,
                onPrimary = Color(0xFF00201B),
                primaryContainer = Color(0xFF0F3D36),
                onPrimaryContainer = Color(0xFFB8F5EA),
                secondary = Color(0xFFA5B4FC),
                onSecondary = Color(0xFF141B4D),
                tertiary = Color(0xFFF0ABFC),
                background = if (prefs.mode == "amoled") Color.Black else Color(0xFF0B0F17),
                onBackground = Color(0xFFE6EDF3),
                surface = Color(0xFF0B0F17),
                onSurface = Color(0xFFE6EDF3),
                surfaceVariant = Color(0xFF131A26),
                onSurfaceVariant = Color(0xFFAAB4C3),
                outline = Color(0xFF2A3342),
                error = Color(0xFFF87171),
                onError = Color(0xFF2A0505),
            )
        } else {
            lightColorScheme(primary = accent, secondary = Color(0xFF4F46E5))
        }
    MaterialTheme(
        colorScheme = scheme,
        content = content,
    )
}

@Composable
private fun NativeApp() {
    val context = LocalContext.current
    val core = remember { OmniCore.get(context) }
    val scope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }

    fun showMessage(text: String) {
        if (text.isBlank()) return
        scope.launch {
            snackbarHostState.currentSnackbarData?.dismiss()
            snackbarHostState.showSnackbar(text, withDismissAction = true)
        }
    }

    // ---- Core version ---------------------------------------------------------------------
    val appVersion = remember { AppDiagnostics.versionName(context) }
    var coreVersion by remember { mutableStateOf<String?>(null) }
    var coreError by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) {
        core.coreVersion().fold(
            onSuccess = { coreVersion = it },
            onFailure = { coreError = it.message ?: "native core unavailable" },
        )
    }

    // ---- VPN ------------------------------------------------------------------------------
    var vpnStatus by remember { mutableStateOf<NativeVpnStatus?>(null) }
    var vpnBusy by remember { mutableStateOf(false) }
    var showNodesDialog by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        // Pre-initialize the Rust VPN engine on Dispatchers.IO (the wrapper handles it).
        val initialized = core.ensureVpnInitialized().getOrNull()
        if (initialized != null && initialized.nodeCount == 0u) {
            val savedPayload = SecureSecretStore.get(context, SECRET_VPN_NODES)
            val savedSubscription = SecureSecretStore.get(context, SECRET_VPN_SUBSCRIPTION)
            when {
                !savedPayload.isNullOrBlank() -> core.vpnSetNodes(savedPayload)
                !savedSubscription.isNullOrBlank() -> core.vpnRefreshNodes(savedSubscription)
            }
        }
        var lastSourceRouteKey: String? = null

        suspend fun retrySourcesOnRoute(status: NativeVpnStatus?) {
            if (status?.state != OmniCore.VPN_STATE_RUNNING) return
            val key = "${status.proxyHost}:${status.proxyPort}"
            if (key == lastSourceRouteKey) return
            lastSourceRouteKey = key
            val (mode, socksPort) = core.currentRouteForSources()
            NativeSourcesCodec.restoreDeezerIfStored(context, core, mode, socksPort)
        }
        val initialStatus = core.vpnStatus().getOrNull()
        vpnStatus = initialStatus
        retrySourcesOnRoute(initialStatus)
        while (true) {
            delay(2_000)
            val status = core.vpnStatus().getOrNull()
            status?.let { vpnStatus = it }
            retrySourcesOnRoute(status)
        }
    }

    // ---- Saved source credentials (Deezer ARL, Qobuz, Monochrome) --------------------------
    LaunchedEffect(Unit) {
        val (mode, socksPort) = core.currentRouteForSources()
        // Best-effort: saved credentials configure the Rust source registry before search/playback.
        NativeSourcesCodec.loadStoredSources(context, core, mode, socksPort)
    }

    // ---- Saved streaming accounts (Spotify sp_dc/sp_key, YouTube cookie) -------------------
    LaunchedEffect(Unit) {
        // Applies the stored account secrets to the Rust registry without any network I/O.
        NativeAccountsStore.restore(context, core)
    }

    fun toggleVpn() {
        if (vpnBusy) return
        scope.launch {
            vpnBusy = true
            try {
                val current = core.vpnStatus().getOrNull() ?: vpnStatus
                val state = current?.state ?: OmniCore.VPN_STATE_STOPPED
                if (state == OmniCore.VPN_STATE_RUNNING || state == OmniCore.VPN_STATE_STARTING) {
                    core.vpnStop().fold(
                        onSuccess = { status ->
                            vpnStatus = status
                            status.lastError?.takeIf { it.isNotBlank() }?.let { showMessage(it) }
                        },
                        onFailure = { showMessage(it.message ?: "VPN stop failed") },
                    )
                } else {
                    val initialized = core.ensureVpnInitialized()
                    val initStatus = initialized.getOrNull()
                    if (initialized.isFailure) {
                        showMessage(
                            initialized.exceptionOrNull()?.message
                                ?: context.getString(R.string.vpn_button_error),
                        )
                    } else if (initStatus != null && initStatus.nodeCount == 0u) {
                        showMessage(context.getString(R.string.vpn_no_nodes))
                    } else {
                        core
                            .vpnStart(
                                mode =
                                    if (VpnPreferences.isVpnOnlySelected(context)) {
                                        OmniCore.VPN_MODE_VPN_ONLY
                                    } else {
                                        OmniCore.VPN_MODE_AUTO
                                    },
                                port = OmniCore.DEFAULT_VPN_PORT,
                                nodePayload = null,
                            ).fold(
                                onSuccess = { status ->
                                    vpnStatus = status
                                    if (status.state == OmniCore.VPN_STATE_ERROR) {
                                        showMessage(
                                            status.lastError?.takeIf { it.isNotBlank() }
                                                ?: context.getString(R.string.vpn_button_error),
                                        )
                                    }
                                },
                                onFailure = { error ->
                                    showMessage(error.message ?: context.getString(R.string.vpn_button_error))
                                },
                            )
                    }
                }
            } finally {
                core.vpnStatus().getOrNull()?.let { vpnStatus = it }
                vpnBusy = false
            }
        }
    }

    // ---- Playback service connection ------------------------------------------------------
    var controller by remember { mutableStateOf<MediaController?>(null) }
    DisposableEffect(context) {
        var disposed = false
        val token = SessionToken(context, ComponentName(context, PlaybackService::class.java))
        val controllerFuture = MediaController.Builder(context, token).buildAsync()
        controllerFuture.addListener(
            {
                if (disposed) return@addListener
                try {
                    controller = controllerFuture.get()
                } catch (e: Exception) {
                    showMessage(e.message ?: "player connection failed")
                }
            },
            ContextCompat.getMainExecutor(context),
        )
        onDispose {
            disposed = true
            MediaController.releaseFuture(controllerFuture)
            controller = null
        }
    }

    LaunchedEffect(controller) {
        val active = controller ?: return@LaunchedEffect
        val listener =
            object : Player.Listener {
                override fun onPlayerError(error: PlaybackException) {
                    val detail = error.message?.takeIf { it.isNotBlank() } ?: error.errorCodeName
                    showMessage(context.getString(R.string.playback_error, detail))
                }

                override fun onMediaItemTransition(
                    mediaItem: MediaItem?,
                    reason: Int,
                ) {
                    if (mediaItem != null) {
                        // Reports the listen to Deezer when the toggle is on and the item has a
                        // Deezer id in its source hints (no-op otherwise).
                        scope.launch { maybeLogDeezerListen(core, context, mediaItem) }
                    }
                }
            }
        active.addListener(listener)
        try {
            awaitCancellation()
        } finally {
            active.removeListener(listener)
        }
    }

    fun playItems(items: List<MediaItem>) {
        val active = controller
        if (active == null) {
            showMessage(context.getString(R.string.player_not_connected))
            return
        }
        if (items.isEmpty()) return
        active.setMediaItems(items)
        active.prepare()
        active.play()
    }

    fun playLocalTrack(track: NativeTrack) {
        playItems(listOf(track.toLocalMediaItem(CoverArtProvider.cachedCoverUri(context, track.id))))
    }

    fun playSearchTrack(
        track: NativeTrack,
        requireYoutubeId: Boolean = true,
    ) {
        val item =
            when {
                !track.localPath.isNullOrBlank() ->
                    track.toLocalMediaItem(CoverArtProvider.cachedCoverUri(context, track.id))
                requireYoutubeId -> track.toRemoteMediaItem(requireYoutubeId = true)
                else -> track.toRemoteMediaItem(requireYoutubeId = false)
            }
        if (item == null) {
            showMessage(context.getString(R.string.search_no_video_id))
            return
        }
        playItems(listOf(item))
    }

    fun playRadioStation(station: RadioStation) {
        playItems(listOf(station.toMediaItem()))
    }

    fun playTrackQueue(
        tracks: List<NativeTrack>,
        startIndex: Int = 0,
    ) {
        val active = controller
        if (active == null) {
            showMessage(context.getString(R.string.player_not_connected))
            return
        }
        val playable =
            tracks.mapNotNull { track ->
                val item =
                    track.toPlayableMediaItem(
                        CoverArtProvider.cachedCoverUri(context, track.id),
                    )
                item?.let { track to it }
            }
        if (playable.isEmpty()) return
        val items = playable.map { it.second }
        val requestedId = tracks.getOrNull(startIndex)?.id
        val resolvedStart =
            playable.indexOfFirst { it.first.id == requestedId }.takeIf { it >= 0 } ?: 0
        active.setMediaItems(items, resolvedStart, 0L)
        active.prepare()
        active.play()
    }

    // ---- Notifications permission ---------------------------------------------------------
    val notificationPermissionLauncher =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { }
    LaunchedEffect(Unit) {
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }

    // ---- Local library scan ---------------------------------------------------------------
    val defaultPath =
        remember {
            File(Environment.getExternalStorageDirectory(), "Music").absolutePath
        }
    var localPath by rememberSaveable { mutableStateOf(defaultPath) }
    var scanning by remember { mutableStateOf(false) }
    var scanReport by remember { mutableStateOf(LibraryStore.scanReport()) }
    var scanError by remember { mutableStateOf<String?>(null) }

    fun runScan(path: String) {
        if (scanning) return
        scanning = true
        scanError = null
        scope.launch {
            core.scanLocalLibrary(path).fold(
                onSuccess = { report ->
                    LibraryStore.setScanReport(report)
                    scanReport = report
                },
                onFailure = { scanError = it.message ?: "scan failed" },
            )
            scanning = false
        }
    }

    val scanPermission =
        remember {
            if (Build.VERSION.SDK_INT >= 33) {
                Manifest.permission.READ_MEDIA_AUDIO
            } else {
                Manifest.permission.READ_EXTERNAL_STORAGE
            }
        }
    var pendingScanPath by remember { mutableStateOf<String?>(null) }
    val permissionLauncher =
        rememberLauncherForActivityResult(
            ActivityResultContracts.RequestPermission(),
        ) { granted ->
            val pending = pendingScanPath
            pendingScanPath = null
            if (granted && pending != null) {
                runScan(pending)
            } else {
                showMessage(context.getString(R.string.wave_permission_needed))
            }
        }

    fun requestScan(rawPath: String) {
        val path = rawPath.trim()
        if (path.isEmpty()) {
            showMessage(context.getString(R.string.wave_empty_path))
            return
        }
        if (ContextCompat.checkSelfPermission(context, scanPermission) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            runScan(path)
        } else {
            pendingScanPath = path
            permissionLauncher.launch(scanPermission)
        }
    }

    val treeLauncher =
        rememberLauncherForActivityResult(
            ActivityResultContracts.OpenDocumentTree(),
        ) { uri ->
            if (uri != null) {
                val resolved = resolveTreeUriToPath(uri)
                if (resolved != null) {
                    localPath = resolved
                    requestScan(resolved)
                } else {
                    showMessage(context.getString(R.string.wave_folder_unresolved))
                }
            }
        }

    // ---- My Wave (offline Rust planner) ---------------------------------------------------
    var wavePlan by remember { mutableStateOf<NativeWavePlan?>(null) }
    var waveGenerating by remember { mutableStateOf(false) }

    fun generateWave() {
        val tracks = scanReport?.tracks.orEmpty()
        if (tracks.isEmpty()) {
            showMessage(context.getString(R.string.wave_no_tracks))
            return
        }
        if (waveGenerating) return
        waveGenerating = true
        scope.launch {
            val favorites = LibraryStore.favorites().mapNotNull { rawTrackId(it.mediaId) }
            val recent = LibraryStore.recent().mapNotNull { rawTrackId(it.mediaId) }
            core.waveGenerateLocal(tracks, favorites, recent).fold(
                onSuccess = { plan ->
                    wavePlan = plan
                    if (plan.tracks.isEmpty()) {
                        showMessage(context.getString(R.string.wave_plan_empty))
                    } else {
                        showMessage(context.getString(R.string.wave_plan_ready, plan.tracks.size))
                    }
                },
                onFailure = { showMessage(it.message ?: "wave failed") },
            )
            waveGenerating = false
        }
    }

    // ---- Search ---------------------------------------------------------------------------
    var searchQuery by rememberSaveable { mutableStateOf("") }
    var searchResults by remember { mutableStateOf<List<NativeTrack>>(emptyList()) }
    var searchLoading by remember { mutableStateOf(false) }
    var searchError by remember { mutableStateOf<String?>(null) }
    var searchPerformed by remember { mutableStateOf(false) }
    var searchMode by rememberSaveable { mutableStateOf("ytm") }
    var subsonicBaseUrl by rememberSaveable { mutableStateOf("") }
    var subsonicUser by rememberSaveable { mutableStateOf("") }
    var subsonicPassword by remember { mutableStateOf("") }
    LaunchedEffect(Unit) {
        subsonicBaseUrl = SecureSecretStore.get(context, SECRET_SUBSONIC_BASE).orEmpty()
        subsonicUser = SecureSecretStore.get(context, SECRET_SUBSONIC_USER).orEmpty()
        subsonicPassword = SecureSecretStore.get(context, SECRET_SUBSONIC_PASSWORD).orEmpty()
    }

    fun runSearch() {
        val query = searchQuery.trim()
        if (query.isEmpty()) {
            showMessage(context.getString(R.string.search_empty_query))
            return
        }
        if (searchLoading) return
        searchLoading = true
        searchError = null
        searchPerformed = true
        scope.launch {
            when (searchMode) {
                "catalog" -> {
                    core.searchCatalog(query, OmniCore.DEFAULT_SEARCH_LIMIT).fold(
                        onSuccess = { searchResults = it.tracks },
                        onFailure = {
                            searchResults = emptyList()
                            searchError = it.message ?: "catalog search failed"
                        },
                    )
                }
                "subsonic" -> {
                    val base = subsonicBaseUrl.trim()
                    val user = subsonicUser.trim()
                    if (base.isEmpty() || user.isEmpty() || subsonicPassword.isEmpty()) {
                        searchResults = emptyList()
                        searchError = "Укажите OpenSubsonic сервер, логин и пароль"
                    } else {
                        SecureSecretStore.put(context, SECRET_SUBSONIC_BASE, base)
                        SecureSecretStore.put(context, SECRET_SUBSONIC_USER, user)
                        SecureSecretStore.put(context, SECRET_SUBSONIC_PASSWORD, subsonicPassword)
                        core.opensubsonicSearchJson(base, user, subsonicPassword, query, 50u).fold(
                            onSuccess = { raw ->
                                searchResults = parseCanonicalTrackList(raw).map { importedToNativeTrack(it) }
                            },
                            onFailure = {
                                searchResults = emptyList()
                                searchError = it.message ?: "OpenSubsonic search failed"
                            },
                        )
                    }
                }
                else -> {
                    core.searchYtm(query, OmniCore.DEFAULT_SEARCH_LIMIT).fold(
                        onSuccess = { searchResults = it },
                        onFailure = {
                            searchResults = emptyList()
                            searchError = it.message ?: "search failed"
                        },
                    )
                }
            }
            searchLoading = false
        }
    }

    fun downloadTrack(track: NativeTrack) {
        showMessage(context.getString(R.string.search_download_started, track.title))
        scope.launch {
            performCatalogDownload(
                context = context,
                core = core,
                title = track.title,
                artists = track.artists,
                album = track.album,
                durationMs = track.durationMs,
                youtubeId = track.youtubeId,
                format = "auto",
                sourceHints = track.sourceHints,
            ).fold(
                onSuccess = { raw ->
                    val path = parseDownloadOutcome(raw)?.outputPath
                    showMessage(
                        context.getString(
                            R.string.search_download_done,
                            path?.takeIf { it.isNotBlank() } ?: raw,
                        ),
                    )
                },
                onFailure = { showMessage(it.message ?: "download failed") },
            )
        }
    }

    // ---- Radio catalog --------------------------------------------------------------------
    var radioStations by remember { mutableStateOf<List<RadioStation>?>(null) }
    var radioError by remember { mutableStateOf<String?>(null) }
    var radioQuery by rememberSaveable { mutableStateOf("") }
    var radioSearchResults by remember { mutableStateOf<List<RadioStation>?>(null) }
    var radioSearching by remember { mutableStateOf(false) }
    var radioSearchError by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) {
        try {
            radioStations =
                withContext(Dispatchers.IO) {
                    val stations = RadioCatalog.load(context)
                    runCatching { OmniDatabase.get(context).upsertRadioStations(stations) }
                    stations
                }
        } catch (e: Exception) {
            radioError = e.message ?: e.javaClass.simpleName
        }
    }

    fun runRadioSearch() {
        val query = radioQuery.trim()
        if (query.isEmpty()) {
            showMessage(context.getString(R.string.search_empty_query))
            return
        }
        if (radioSearching) return
        radioSearching = true
        radioSearchError = null
        scope.launch {
            core.searchRadio(query, 30u).fold(
                onSuccess = { results ->
                    radioSearchResults =
                        results.map {
                            RadioStation(
                                id = it.id,
                                name = it.name,
                                streamUrl = it.streamUrl,
                                homepage = null,
                                faviconUrl = null,
                                countryCode = it.countryCode,
                                tags = emptyList(),
                                codec = it.codec,
                                bitrateKbps = it.bitrateKbps.toInt(),
                                regionRoute = it.regionRoute,
                                isCustom = false,
                            )
                        }
                },
                onFailure = {
                    radioSearchResults = null
                    radioSearchError = it.message ?: "radio search failed"
                },
            )
            radioSearching = false
        }
    }

    // ---- Radio recording ------------------------------------------------------------------
    var recordingStationId by remember { mutableStateOf<String?>(null) }
    var recordingStartedAt by remember { mutableStateOf(0L) }

    fun toggleRecording(station: RadioStation) {
        val activeId = recordingStationId
        scope.launch {
            if (activeId == station.id) {
                core.radioRecordingStop(station.id).fold(
                    onSuccess = { path ->
                        val endedAt = System.currentTimeMillis()
                        val size = runCatching { File(path).length() }.getOrDefault(0L)
                        runCatching {
                            OmniDatabase.get(context).addRadioRecording(
                                stationId = station.id,
                                path = path,
                                startedAtMs = recordingStartedAt.takeIf { it > 0L } ?: endedAt,
                                endedAtMs = endedAt,
                                sizeBytes = size,
                                format = "stream",
                            )
                        }
                        recordingStationId = null
                        showMessage("Запись сохранена: $path")
                    },
                    onFailure = { showMessage(it.message ?: "recording stop failed") },
                )
            } else if (activeId != null) {
                showMessage("Сначала остановите текущую запись ($activeId)")
            } else {
                val dir =
                    File(context.getExternalFilesDir(null) ?: context.filesDir, "recordings")
                        .apply { mkdirs() }
                        .absolutePath
                core
                    .radioRecordingStart(
                        stationId = station.id,
                        outputDirectory = dir,
                        streamUrl = station.streamUrl,
                        stationName = station.name,
                        regionRoute = station.regionRoute,
                        splitByTrack = false,
                    ).fold(
                        onSuccess = {
                            recordingStationId = station.id
                            recordingStartedAt = System.currentTimeMillis()
                            showMessage("Запись начата: ${station.name}")
                        },
                        onFailure = { showMessage(it.message ?: "recording start failed") },
                    )
            }
        }
    }

    // ---- Real alarms: re-arm persisted alarms on every app start --------------------------
    // Covers alarms created before AlarmManager scheduling existed and re-applies exact alarms
    // after the user grants exact-alarm access in system settings.
    LaunchedEffect(Unit) {
        withContext(Dispatchers.IO) {
            val alarms = runCatching { OmniDatabase.get(context).listAlarms() }.getOrDefault(emptyList())
            AlarmScheduler.rescheduleAll(context.applicationContext, alarms)
        }
    }

    // ---- UI -------------------------------------------------------------------------------
    var selectedTab by rememberSaveable { mutableStateOf(0) }

    val vpnLabelRes =
        when {
            vpnBusy -> R.string.vpn_button_busy
            vpnStatus?.state == OmniCore.VPN_STATE_RUNNING -> R.string.vpn_button_on
            vpnStatus?.state == OmniCore.VPN_STATE_STARTING -> R.string.vpn_button_starting
            vpnStatus?.state == OmniCore.VPN_STATE_ERROR -> R.string.vpn_button_error
            else -> R.string.vpn_button_off
        }

    Scaffold(
        modifier = Modifier.fillMaxSize(),
        containerColor = MaterialTheme.colorScheme.background,
        snackbarHost = { SnackbarHost(snackbarHostState) },
        topBar = {
            CenterAlignedTopAppBar(
                colors =
                    TopAppBarDefaults.topAppBarColors(
                        containerColor = MaterialTheme.colorScheme.background,
                        titleContentColor = MaterialTheme.colorScheme.onBackground,
                    ),
                title = {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(
                            text = stringResource(R.string.app_name),
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                        )
                        Text(
                            text =
                                when {
                                    coreVersion != null ->
                                        stringResource(
                                            R.string.app_core_version_format,
                                            appVersion,
                                            coreVersion.orEmpty(),
                                        )
                                    coreError != null ->
                                        stringResource(R.string.app_version_core_error_format, appVersion)
                                    else ->
                                        stringResource(R.string.app_version_core_loading_format, appVersion)
                                },
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                        )
                    }
                },
                actions = {
                    FilledTonalButton(
                        onClick = { toggleVpn() },
                        enabled = !vpnBusy,
                        modifier = Modifier.padding(end = 6.dp),
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                    ) {
                        Text(
                            text = stringResource(vpnLabelRes),
                            style = MaterialTheme.typography.labelMedium,
                            maxLines = 1,
                        )
                    }
                },
            )
        },
    ) { padding ->
        Column(
            modifier =
                Modifier
                    .fillMaxSize()
                    .padding(padding)
                    .imePadding(),
        ) {
            VpnStatusRow(
                status = vpnStatus,
                onOpenNodes = { showNodesDialog = true },
            )
            PrimaryScrollableTabRow(
                selectedTabIndex = selectedTab,
                containerColor = MaterialTheme.colorScheme.background,
                edgePadding = 4.dp,
            ) {
                val tabLabels =
                    listOf(
                        R.string.tab_wave,
                        R.string.tab_search,
                        R.string.tab_radio,
                        R.string.tab_dsp,
                        R.string.tab_downloads,
                        R.string.tab_sync,
                        R.string.tab_library,
                        R.string.tab_tools,
                    )
                tabLabels.forEachIndexed { index, labelRes ->
                    Tab(
                        selected = selectedTab == index,
                        onClick = { selectedTab = index },
                        text = { Text(stringResource(labelRes), maxLines = 1) },
                    )
                }
            }
            Box(modifier = Modifier.fillMaxSize()) {
                when (selectedTab) {
                    0 ->
                        WaveTab(
                            core = core,
                            path = localPath,
                            onPathChange = { localPath = it },
                            scanning = scanning,
                            report = scanReport,
                            scanError = scanError,
                            onPickFolder = { treeLauncher.launch(null) },
                            onScan = { requestScan(localPath) },
                            controllerReady = controller != null,
                            onPlayLocal = { playLocalTrack(it) },
                            onPlayTracks = { tracks, index -> playTrackQueue(tracks, index) },
                            wavePlan = wavePlan,
                            waveGenerating = waveGenerating,
                            onGenerateWave = { generateWave() },
                        )
                    1 ->
                        SearchTab(
                            query = searchQuery,
                            onQueryChange = { searchQuery = it },
                            loading = searchLoading,
                            results = searchResults,
                            error = searchError,
                            performed = searchPerformed,
                            controllerReady = controller != null,
                            onSearch = { runSearch() },
                            onPlay = { playSearchTrack(it, requireYoutubeId = searchMode == "ytm") },
                            onDownload = { downloadTrack(it) },
                            mode = searchMode,
                            onModeChange = {
                                searchMode = it
                                searchPerformed = false
                                searchResults = emptyList()
                                searchError = null
                            },
                            subsonicBaseUrl = subsonicBaseUrl,
                            onSubsonicBaseUrlChange = { subsonicBaseUrl = it },
                            subsonicUser = subsonicUser,
                            onSubsonicUserChange = { subsonicUser = it },
                            subsonicPassword = subsonicPassword,
                            onSubsonicPasswordChange = { subsonicPassword = it },
                        )
                    2 ->
                        RadioTab(
                            stations = radioSearchResults ?: radioStations,
                            error = radioSearchError ?: radioError,
                            controllerReady = controller != null,
                            onPlay = { playRadioStation(it) },
                            query = radioQuery,
                            onQueryChange = { radioQuery = it },
                            searching = radioSearching,
                            onSearch = { runRadioSearch() },
                            recordingStationId = recordingStationId,
                            onToggleRecording = { toggleRecording(it) },
                        )
                    3 -> DspTab(core = core, onMessage = { showMessage(it) })
                    4 -> DownloadsTab(core = core, onMessage = { showMessage(it) })
                    5 -> SyncTab(core = core, onMessage = { showMessage(it) })
                    6 -> LibraryTab(core = core, controller = controller, onMessage = { showMessage(it) })
                    else ->
                        ToolsTab(
                            core = core,
                            coreVersion = coreVersion,
                            controller = controller,
                            appVersion = appVersion,
                            onMessage = { showMessage(it) },
                        )
                }
            }
        }
    }

    if (showNodesDialog) {
        VpnNodesDialog(
            core = core,
            onDismiss = { showNodesDialog = false },
            onMessage = { showMessage(it) },
            onNodesChanged = {
                scope.launch {
                    core.vpnStatus().getOrNull()?.let { vpnStatus = it }
                }
            },
        )
    }
}

@Composable
private fun VpnStatusRow(
    status: NativeVpnStatus?,
    onOpenNodes: () -> Unit,
) {
    val stateLabel =
        when (status?.state) {
            OmniCore.VPN_STATE_RUNNING -> stringResource(R.string.vpn_status_running)
            OmniCore.VPN_STATE_STARTING -> stringResource(R.string.vpn_status_starting)
            OmniCore.VPN_STATE_ERROR -> stringResource(R.string.vpn_status_error)
            else -> stringResource(R.string.vpn_status_stopped)
        }
    val activeSuffix =
        status
            ?.activeNode
            ?.takeIf { it.isNotBlank() }
            ?.let {
                stringResource(R.string.vpn_active_node_format, it)
            }.orEmpty()
    val errorSuffix =
        status
            ?.lastError
            ?.takeIf { it.isNotBlank() }
            ?.let { " · $it" }
            .orEmpty()
    val suffix = activeSuffix + errorSuffix
    val line =
        if (status != null && status.state == OmniCore.VPN_STATE_RUNNING) {
            stringResource(
                R.string.vpn_status_format,
                status.proxyHost.ifBlank { "127.0.0.1" },
                status.proxyPort.toInt(),
                status.nodeCount.toInt(),
                suffix,
            )
        } else {
            stringResource(
                R.string.vpn_status_plain_format,
                stateLabel,
                status?.nodeCount?.toInt() ?: 0,
                suffix,
            )
        }
    val dotColor =
        when (status?.state) {
            OmniCore.VPN_STATE_RUNNING -> Color(0xFF34D399)
            OmniCore.VPN_STATE_STARTING -> Color(0xFFFBBF24)
            OmniCore.VPN_STATE_ERROR -> MaterialTheme.colorScheme.error
            else -> MaterialTheme.colorScheme.outline
        }
    Row(
        modifier =
            Modifier
                .fillMaxWidth()
                .padding(start = 16.dp, end = 6.dp, top = 2.dp, bottom = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            modifier =
                Modifier
                    .size(8.dp)
                    .background(dotColor, CircleShape),
        )
        Spacer(Modifier.width(8.dp))
        Text(
            text = line,
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        TextButton(onClick = onOpenNodes) {
            Text(stringResource(R.string.vpn_nodes_button))
        }
    }
}

@Composable
private fun WaveTab(
    core: OmniCore,
    path: String,
    onPathChange: (String) -> Unit,
    scanning: Boolean,
    report: NativeScanReport?,
    scanError: String?,
    onPickFolder: () -> Unit,
    onScan: () -> Unit,
    controllerReady: Boolean,
    onPlayLocal: (NativeTrack) -> Unit,
    onPlayTracks: (List<NativeTrack>, Int) -> Unit,
    wavePlan: NativeWavePlan?,
    waveGenerating: Boolean,
    onGenerateWave: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var flowTracks by remember { mutableStateOf<List<NativeTrack>>(emptyList()) }
    var flowLoading by remember { mutableStateOf(false) }
    var flowError by remember { mutableStateOf<String?>(null) }
    var flowTuners by remember { mutableStateOf<List<DeezerFlowTuner>>(emptyList()) }
    var flowTunerId by rememberSaveable { mutableStateOf("") }
    var flowTunerLoading by remember { mutableStateOf(false) }
    var chartsTracks by remember { mutableStateOf<List<NativeTrack>>(emptyList()) }
    var chartsLoading by remember { mutableStateOf(false) }
    var chartsError by remember { mutableStateOf<String?>(null) }
    var chartsProvider by remember { mutableStateOf(NativeFeatureSettings.chartsProvider(context)) }
    var chartsCountry by rememberSaveable { mutableStateOf(NativeFeatureSettings.chartsCountry(context).orEmpty()) }

    suspend fun loadFlowTuners() {
        if (flowTunerLoading) return
        flowTunerLoading = true
        flowError = null
        core.deezerFlowTunersJson().fold(
            onSuccess = { raw ->
                val parsed = parseDeezerFlowTuners(raw)
                flowTuners = parsed
                if (parsed.isEmpty()) {
                    flowError = context.getString(R.string.deezer_flow_tuners_empty)
                } else if (parsed.none { it.id == flowTunerId }) {
                    flowTunerId = ""
                }
            },
            onFailure = {
                flowError = it.message ?: context.getString(R.string.deezer_flow_tuners_empty)
            },
        )
        flowTunerLoading = false
    }

    suspend fun loadFlow() {
        if (flowLoading) return
        flowLoading = true
        flowError = null
        core.deezerFlowTracksWithTunerJson(25u, flowTunerId.takeIf { it.isNotEmpty() }).fold(
            onSuccess = { raw ->
                flowTracks = parseNativeTracksJson(raw)
                if (flowTracks.isEmpty()) flowError = context.getString(R.string.deezer_lib_no_tracks)
            },
            onFailure = {
                flowTracks = emptyList()
                flowError = it.message ?: context.getString(R.string.deezer_flow_need_login)
            },
        )
        flowLoading = false
    }

    suspend fun loadCharts() {
        if (chartsLoading) return
        chartsLoading = true
        chartsError = null
        core
            .catalogChartsProviderJson(
                provider = chartsProvider,
                country = chartsCountry.trim().takeIf { it.isNotEmpty() },
            ).fold(
                onSuccess = { raw ->
                    chartsTracks = parseNativeTracksJson(raw)
                    if (chartsTracks.isEmpty()) chartsError = context.getString(R.string.charts_empty)
                },
                onFailure = {
                    chartsTracks = emptyList()
                    chartsError = it.message ?: context.getString(R.string.charts_unavailable)
                },
            )
        chartsLoading = false
    }

    LaunchedEffect(Unit) { loadCharts() }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        item(key = "wave-header") {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    text = stringResource(R.string.wave_scan_title),
                    style = MaterialTheme.typography.titleMedium,
                )
                OutlinedTextField(
                    value = path,
                    onValueChange = onPathChange,
                    label = { Text(stringResource(R.string.wave_path_label)) },
                    placeholder = { Text(stringResource(R.string.wave_path_hint)) },
                    singleLine = true,
                    enabled = !scanning,
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(
                        onClick = onPickFolder,
                        enabled = !scanning,
                        modifier = Modifier.weight(1f),
                    ) {
                        Text(stringResource(R.string.wave_pick_folder), maxLines = 1)
                    }
                    Button(
                        onClick = onScan,
                        enabled = !scanning,
                        modifier = Modifier.weight(1f),
                    ) {
                        if (scanning) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(16.dp),
                                strokeWidth = 2.dp,
                                color = MaterialTheme.colorScheme.onPrimary,
                            )
                            Spacer(Modifier.width(8.dp))
                            Text(stringResource(R.string.wave_scanning), maxLines = 1)
                        } else {
                            Text(stringResource(R.string.wave_scan), maxLines = 1)
                        }
                    }
                }
                Button(
                    onClick = onGenerateWave,
                    enabled = !waveGenerating && !scanning && report?.tracks?.isNotEmpty() == true,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        stringResource(
                            if (waveGenerating) R.string.wave_generating else R.string.wave_generate,
                        ),
                    )
                }
                if (wavePlan != null) {
                    Text(
                        text = stringResource(R.string.wave_plan_reason, wavePlan.reason),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                if (scanError != null) {
                    ErrorText(stringResource(R.string.error_generic, scanError))
                }
                if (report == null) {
                    Text(
                        text = stringResource(R.string.wave_idle),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                } else {
                    Text(
                        text =
                            stringResource(
                                R.string.wave_scan_summary,
                                report.audioFiles.toInt(),
                                report.cueSheets.toInt(),
                                report.tracks.size,
                            ),
                        style = MaterialTheme.typography.bodyMedium,
                    )
                    if (report.tracks.isEmpty()) {
                        Text(
                            text = stringResource(R.string.wave_no_tracks),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    if (report.issues.isNotEmpty()) {
                        Text(
                            text =
                                stringResource(
                                    R.string.wave_scan_issues,
                                    report.issues.size,
                                ),
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.error,
                        )
                        report.issues.take(3).forEach { issue ->
                            Text(
                                text = "${issue.path}: ${issue.message}",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }
        }
        item(key = "deezer-flow-header") {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    text = context.getString(R.string.deezer_section_title),
                    style = MaterialTheme.typography.titleMedium,
                    modifier = Modifier.padding(top = 8.dp),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        onClick = { scope.launch { loadFlow() } },
                        enabled = !flowLoading,
                        modifier = Modifier.weight(1f),
                    ) {
                        if (flowLoading) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(16.dp),
                                strokeWidth = 2.dp,
                                color = MaterialTheme.colorScheme.onPrimary,
                            )
                            Spacer(Modifier.width(8.dp))
                        }
                        Text(
                            stringResource(
                                if (flowLoading) R.string.accounts_busy else R.string.deezer_flow_button,
                            ),
                            maxLines = 1,
                        )
                    }
                    OutlinedButton(
                        onClick = { scope.launch { loadFlowTuners() } },
                        enabled = !flowTunerLoading,
                        modifier = Modifier.weight(1f),
                    ) {
                        Text(stringResource(R.string.deezer_flow_tuners_load), maxLines = 1)
                    }
                }
                if (flowTuners.isNotEmpty()) {
                    Row(
                        modifier = Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        FilterChip(
                            selected = flowTunerId.isEmpty(),
                            onClick = { flowTunerId = "" },
                            label = { Text(stringResource(R.string.deezer_flow_tuner_none), maxLines = 1) },
                        )
                        flowTuners.forEach { tuner ->
                            FilterChip(
                                selected = flowTunerId == tuner.id,
                                onClick = { flowTunerId = tuner.id },
                                label = { Text(tuner.title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                            )
                        }
                    }
                    Text(
                        text = context.getString(R.string.deezer_flow_tuners_loaded, flowTuners.size),
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                flowError?.let { ErrorText(it) }
            }
        }
        if (flowTracks.isNotEmpty()) {
            itemsIndexed(
                items = flowTracks,
                key = { index, track -> "flow:$index:${track.id}" },
            ) { index, track ->
                val artists =
                    track.artists.joinToString(", ").ifBlank {
                        stringResource(R.string.unknown_artist)
                    }
                TrackRow(
                    title = track.title,
                    subtitle = artists,
                    trailing = formatDurationMs(track.durationMs.toLong()),
                    explicit = track.isExplicit,
                    enabled = controllerReady,
                    onClick = { onPlayTracks(flowTracks, index) },
                )
            }
        }
        item(key = "deezer-charts-header") {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(
                    text = stringResource(R.string.charts_title),
                    style = MaterialTheme.typography.titleMedium,
                    modifier = Modifier.padding(top = 8.dp),
                )
                Text(
                    text = stringResource(R.string.charts_provider_label),
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    FilterChip(
                        selected = chartsProvider == CHARTS_PROVIDER_DEEZER,
                        onClick = {
                            chartsProvider = CHARTS_PROVIDER_DEEZER
                            NativeFeatureSettings.setChartsSelection(context, chartsProvider, chartsCountry)
                            scope.launch { loadCharts() }
                        },
                        label = { Text(stringResource(R.string.charts_provider_deezer), maxLines = 1) },
                    )
                    FilterChip(
                        selected = chartsProvider == CHARTS_PROVIDER_APPLE,
                        onClick = {
                            chartsProvider = CHARTS_PROVIDER_APPLE
                            NativeFeatureSettings.setChartsSelection(context, chartsProvider, chartsCountry)
                            scope.launch { loadCharts() }
                        },
                        label = { Text(stringResource(R.string.charts_provider_apple), maxLines = 1) },
                    )
                }
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    OutlinedTextField(
                        value = chartsCountry,
                        onValueChange = { value ->
                            chartsCountry = value.filter { it.isLetter() }.take(2).uppercase()
                        },
                        label = { Text(stringResource(R.string.charts_country_label)) },
                        singleLine = true,
                        modifier = Modifier.weight(1f),
                    )
                    OutlinedButton(
                        onClick = {
                            NativeFeatureSettings.setChartsSelection(context, chartsProvider, chartsCountry)
                            scope.launch { loadCharts() }
                        },
                        enabled = !chartsLoading,
                    ) { Text(stringResource(R.string.charts_refresh), maxLines = 1) }
                }
                if (chartsLoading) {
                    CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                }
                chartsError?.let { ErrorText(it) }
            }
        }
        if (chartsTracks.isNotEmpty()) {
            itemsIndexed(
                items = chartsTracks,
                key = { index, track -> "chart:$index:${track.id}" },
            ) { index, track ->
                val artists =
                    track.artists.joinToString(", ").ifBlank {
                        stringResource(R.string.unknown_artist)
                    }
                TrackRow(
                    title = track.title,
                    subtitle = artists,
                    trailing = formatDurationMs(track.durationMs.toLong()),
                    explicit = track.isExplicit,
                    enabled = controllerReady,
                    onClick = { onPlayTracks(chartsTracks, index) },
                )
            }
        }
        if (report != null && report.tracks.isNotEmpty()) {
            itemsIndexed(
                items = report.tracks,
                key = { index, track -> "$index:${track.id}" },
            ) { _, track ->
                val artists =
                    track.artists.joinToString(", ").ifBlank {
                        stringResource(R.string.unknown_artist)
                    }
                TrackRow(
                    title = track.title,
                    subtitle = artists,
                    trailing = formatDurationMs(track.durationMs.toLong()),
                    explicit = track.isExplicit,
                    enabled = controllerReady,
                    onClick = { onPlayLocal(track) },
                )
            }
        }
        if (wavePlan != null && wavePlan.tracks.isNotEmpty()) {
            item(key = "wave-plan-header") {
                Text(
                    text = stringResource(R.string.wave_plan_tracks_title, wavePlan.tracks.size),
                    style = MaterialTheme.typography.titleSmall,
                    modifier = Modifier.padding(top = 8.dp),
                )
            }
            itemsIndexed(
                items = wavePlan.tracks,
                key = { index, track -> "plan:$index:${track.id}" },
            ) { _, track ->
                val artists =
                    track.artists.joinToString(", ").ifBlank {
                        stringResource(R.string.unknown_artist)
                    }
                TrackRow(
                    title = track.title,
                    subtitle = artists,
                    trailing = formatDurationMs(track.durationMs.toLong()),
                    explicit = track.isExplicit,
                    enabled = controllerReady,
                    onClick = { onPlayLocal(track) },
                )
            }
        }
    }
}

@Composable
private fun SearchTab(
    query: String,
    onQueryChange: (String) -> Unit,
    loading: Boolean,
    results: List<NativeTrack>,
    error: String?,
    performed: Boolean,
    controllerReady: Boolean,
    onSearch: () -> Unit,
    onPlay: (NativeTrack) -> Unit,
    onDownload: (NativeTrack) -> Unit,
    mode: String,
    onModeChange: (String) -> Unit,
    subsonicBaseUrl: String,
    onSubsonicBaseUrlChange: (String) -> Unit,
    subsonicUser: String,
    onSubsonicUserChange: (String) -> Unit,
    subsonicPassword: String,
    onSubsonicPasswordChange: (String) -> Unit,
) {
    Column(
        modifier =
            Modifier
                .fillMaxSize()
                .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf("ytm" to "YouTube Music", "catalog" to "Каталог", "subsonic" to "OpenSubsonic").forEach { (key, label) ->
                if (mode == key) {
                    Button(onClick = {}, contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp)) {
                        Text(label, maxLines = 1)
                    }
                } else {
                    OutlinedButton(
                        onClick = { onModeChange(key) },
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                    ) { Text(label, maxLines = 1) }
                }
            }
        }
        if (mode == "subsonic") {
            OutlinedTextField(
                value = subsonicBaseUrl,
                onValueChange = onSubsonicBaseUrlChange,
                label = { Text("OpenSubsonic URL (например, https://host/rest)") },
                singleLine = true,
                enabled = !loading,
                modifier = Modifier.fillMaxWidth(),
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    value = subsonicUser,
                    onValueChange = onSubsonicUserChange,
                    label = { Text("Логин") },
                    singleLine = true,
                    enabled = !loading,
                    modifier = Modifier.weight(1f),
                )
                OutlinedTextField(
                    value = subsonicPassword,
                    onValueChange = onSubsonicPasswordChange,
                    label = { Text("Пароль") },
                    singleLine = true,
                    enabled = !loading,
                    modifier = Modifier.weight(1f),
                )
            }
        }
        OutlinedTextField(
            value = query,
            onValueChange = onQueryChange,
            label = {
                Text(
                    stringResource(
                        if (mode ==
                            "ytm"
                        ) {
                            R.string.search_label
                        } else {
                            R.string.search_label_generic
                        },
                    ),
                )
            },
            placeholder = { Text(stringResource(R.string.search_hint)) },
            singleLine = true,
            enabled = !loading,
            modifier = Modifier.fillMaxWidth(),
        )
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Button(onClick = onSearch, enabled = !loading) {
                if (loading) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(16.dp),
                        strokeWidth = 2.dp,
                        color = MaterialTheme.colorScheme.onPrimary,
                    )
                    Spacer(Modifier.width(8.dp))
                    Text(stringResource(R.string.search_progress))
                } else {
                    Text(stringResource(R.string.search_action))
                }
            }
            if (performed && !loading && error == null && results.isNotEmpty()) {
                Text(
                    text = stringResource(R.string.search_results_count, results.size),
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        if (error != null) {
            ErrorText(stringResource(R.string.error_generic, error))
        }
        if (performed && !loading && error == null && results.isEmpty()) {
            Text(
                text = stringResource(R.string.search_no_results),
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        LazyColumn(
            modifier =
                Modifier
                    .fillMaxWidth()
                    .weight(1f),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            contentPadding = PaddingValues(bottom = 8.dp),
        ) {
            itemsIndexed(
                items = results,
                key = { index, track -> "$index:${track.id}" },
            ) { _, track ->
                val subtitle =
                    listOfNotNull(
                        track.artists.joinToString(", ").takeIf { it.isNotBlank() },
                        track.album?.takeIf { it.isNotBlank() },
                    ).joinToString(" · ")
                TrackRow(
                    title = track.title,
                    subtitle = subtitle,
                    trailing = formatDurationMs(track.durationMs.toLong()),
                    explicit = track.isExplicit,
                    enabled = controllerReady,
                    onClick = { onPlay(track) },
                    trailingContent =
                        if (!track.youtubeId.isNullOrBlank()) {
                            {
                                TextButton(
                                    onClick = { onDownload(track) },
                                    enabled = controllerReady,
                                ) {
                                    Text(stringResource(R.string.search_download))
                                }
                            }
                        } else {
                            null
                        },
                )
            }
        }
    }
}

@Composable
private fun RadioTab(
    stations: List<RadioStation>?,
    error: String?,
    controllerReady: Boolean,
    onPlay: (RadioStation) -> Unit,
    query: String,
    onQueryChange: (String) -> Unit,
    searching: Boolean,
    onSearch: () -> Unit,
    recordingStationId: String?,
    onToggleRecording: (RadioStation) -> Unit,
) {
    Column(modifier = Modifier.fillMaxSize()) {
        Row(
            modifier =
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            OutlinedTextField(
                value = query,
                onValueChange = onQueryChange,
                label = { Text(stringResource(R.string.radio_search_label)) },
                singleLine = true,
                enabled = !searching,
                modifier = Modifier.weight(1f),
            )
            Button(onClick = onSearch, enabled = !searching) {
                if (searching) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(16.dp),
                        strokeWidth = 2.dp,
                        color = MaterialTheme.colorScheme.onPrimary,
                    )
                } else {
                    Text(stringResource(R.string.radio_search_action))
                }
            }
        }
        Box(modifier = Modifier.fillMaxSize()) {
            when {
                error != null ->
                    Box(
                        Modifier
                            .fillMaxSize()
                            .padding(16.dp),
                    ) {
                        ErrorText(stringResource(R.string.radio_error, error))
                    }
                stations == null ->
                    Row(
                        modifier =
                            Modifier
                                .fillMaxSize()
                                .padding(16.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                        Text(
                            text = stringResource(R.string.radio_loading),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                stations.isEmpty() ->
                    Box(
                        Modifier
                            .fillMaxSize()
                            .padding(16.dp),
                    ) {
                        Text(
                            text = stringResource(R.string.radio_empty),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                else ->
                    LazyColumn(
                        modifier = Modifier.fillMaxSize(),
                        contentPadding = PaddingValues(16.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        itemsIndexed(
                            items = stations,
                            key = { index, station -> "$index:${station.id}" },
                        ) { _, station ->
                            val subtitle =
                                listOf(
                                    station.codec,
                                    if (station.bitrateKbps > 0) "${station.bitrateKbps} kbps" else "",
                                    station.countryCode,
                                ).filter { it.isNotBlank() }.joinToString(" · ")
                            TrackRow(
                                title = station.name,
                                subtitle = subtitle.ifBlank { station.regionRoute },
                                trailing = null,
                                explicit = false,
                                enabled = controllerReady,
                                onClick = { onPlay(station) },
                                trailingContent = {
                                    TextButton(onClick = { onToggleRecording(station) }) {
                                        Text(if (recordingStationId == station.id) "Стоп" else "Запись")
                                    }
                                },
                            )
                        }
                    }
            }
        }
    }
}

@Composable
private fun TrackRow(
    title: String,
    subtitle: String,
    trailing: String?,
    explicit: Boolean,
    enabled: Boolean,
    onClick: () -> Unit,
    trailingContent: (@Composable () -> Unit)? = null,
) {
    Card(
        onClick = onClick,
        enabled = enabled,
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier =
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(
                        text = title,
                        style = MaterialTheme.typography.bodyLarge,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false),
                    )
                    if (explicit) {
                        Text(
                            text = stringResource(R.string.search_explicit),
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.error,
                        )
                    }
                }
                if (subtitle.isNotBlank()) {
                    Text(
                        text = subtitle,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            if (!trailing.isNullOrBlank()) {
                Spacer(Modifier.width(8.dp))
                Text(
                    text = trailing,
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (trailingContent != null) {
                Spacer(Modifier.width(4.dp))
                trailingContent()
            }
        }
    }
}

private fun rawTrackId(mediaId: String): String? =
    MediaIds.localTrackId(mediaId)
        ?: MediaIds.ytmVideoId(mediaId)
        ?: mediaId.takeIf { it.isNotBlank() && !it.startsWith("radio:") }

@Composable
private fun ToolsTab(
    core: OmniCore,
    coreVersion: String?,
    controller: MediaController?,
    appVersion: String,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var crashInfo by remember { mutableStateOf(AppDiagnostics.readCrashInfo(context)) }
    var updateCheckData by remember { mutableStateOf<UpdateCheckData?>(null) }
    var updateDownloading by remember { mutableStateOf(false) }
    var downloadedUpdate by remember { mutableStateOf<UpdateDownloadData?>(null) }

    var lyricsTitle by rememberSaveable { mutableStateOf("") }
    var lyricsArtist by rememberSaveable { mutableStateOf("") }
    var lyricsText by remember { mutableStateOf<String?>(null) }
    var lyricsError by remember { mutableStateOf<String?>(null) }
    var lyricsLoading by remember { mutableStateOf(false) }

    var storageReport by remember { mutableStateOf<String?>(null) }
    var storageLoading by remember { mutableStateOf(false) }

    var updateRepo by rememberSaveable { mutableStateOf("thodstein/OmniMusic") }
    var updateText by remember { mutableStateOf<String?>(null) }
    var updateError by remember { mutableStateOf<String?>(null) }
    var updateLoading by remember { mutableStateOf(false) }

    var historyCount by remember { mutableStateOf(0) }
    var recentHistory by remember { mutableStateOf<List<String>>(emptyList()) }

    fun refreshHistory() {
        try {
            val db = OmniDatabase.get(context)
            historyCount = db.playHistoryCount()
            recentHistory =
                db.latestPlayHistory(5).map { item ->
                    val title = item.optString("title").ifBlank { item.optString("trackId") }
                    val artists = item.optString("artists")
                    if (artists.isBlank()) title else "$title — $artists"
                }
        } catch (_: Exception) {
            // history is diagnostic only
        }
    }

    LaunchedEffect(Unit) {
        refreshHistory()
        val root = File(context.filesDir, "storage").apply { mkdirs() }.absolutePath
        storageLoading = true
        core.storageScan(root, 2uL * 1024uL * 1024uL * 1024uL).fold(
            onSuccess = { storageReport = it },
            onFailure = { storageReport = null },
        )
        storageLoading = false
    }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item(key = "tools-theme") {
            ThemeSettingsSection()
        }
        item(key = "tools-trackers") {
            TrackerSettingsSection(core = core, onMessage = onMessage)
        }
        item(key = "tools-sources") {
            SourcesSettingsSection(core = core, onMessage = onMessage)
        }
        item(key = "tools-deezer-flow") {
            DeezerFlowSection(core = core, controller = controller, onMessage = onMessage)
        }
        item(key = "tools-deezer-library") {
            DeezerLibrarySection(core = core, controller = controller, onMessage = onMessage)
        }
        item(key = "tools-spotify") {
            SpotifySection(core = core, controller = controller, onMessage = onMessage)
        }
        item(key = "tools-youtube-account") {
            YoutubeAccountSection(core = core, controller = controller, onMessage = onMessage)
        }
        item(key = "tools-service-import") {
            ServicePlaylistImportSection(core = core, controller = controller, onMessage = onMessage)
        }
        item(key = "tools-youtube-rss") {
            YoutubeRssSection(core = core, controller = controller, onMessage = onMessage)
        }
        item(key = "tools-mic") {
            MicRecognitionSection(core = core, controller = controller, onMessage = onMessage)
        }
        item(key = "tools-podcasts") {
            PodcastsSection(core = core, controller = controller, onMessage = onMessage)
        }
        item(key = "tools-player") {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("Плеер и диагностика", style = MaterialTheme.typography.titleMedium)
                Text(
                    "Версия приложения: $appVersion · ядро: ${coreVersion ?: "недоступно"}",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(
                        onClick = {
                            val sent =
                                controller?.sendCustomCommand(
                                    SessionCommand(PlaybackService.ACTION_SMART_REPLACE, Bundle.EMPTY),
                                    Bundle.EMPTY,
                                )
                            if (sent == null) {
                                onMessage(context.getString(R.string.player_not_connected))
                            } else {
                                sent.addListener(
                                    {
                                        runCatching { sent.get() }.onFailure {
                                            onMessage(it.message ?: "Smart Replace failed")
                                        }
                                    },
                                    ContextCompat.getMainExecutor(context),
                                )
                            }
                        },
                        enabled = controller != null,
                        modifier = Modifier.weight(1f),
                    ) { Text(stringResource(R.string.action_smart_replace)) }
                    OutlinedButton(
                        onClick = { controller?.pause() },
                        enabled = controller != null,
                        modifier = Modifier.weight(1f),
                    ) { Text("Пауза") }
                }
                if (crashInfo != null) {
                    Text(
                        "Последний сбой (crash-last.log):",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.error,
                    )
                    Text(
                        crashInfo!!.lineSequence().take(8).joinToString("\n"),
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    TextButton(
                        onClick = {
                            AppDiagnostics.clearCrashInfo(context)
                            crashInfo = null
                        },
                    ) { Text("Очистить отчёт о сбое") }
                } else {
                    Text(
                        "Сбоев не зафиксировано",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
        item(key = "tools-radio") {
            RadioToolsSection(
                core = core,
                onMessage = { onMessage(it) },
                onPausePlayback = { controller?.pause() },
            )
        }
        item(key = "tools-tags") {
            TagsToolsSection(core = core, onMessage = { onMessage(it) })
        }
        item(key = "tools-lyrics") {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    text = stringResource(R.string.tools_lyrics_title),
                    style = MaterialTheme.typography.titleMedium,
                )
                OutlinedTextField(
                    value = lyricsTitle,
                    onValueChange = { lyricsTitle = it },
                    label = { Text(stringResource(R.string.tools_lyrics_title_label)) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = lyricsArtist,
                    onValueChange = { lyricsArtist = it },
                    label = { Text(stringResource(R.string.tools_lyrics_artist_label)) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                Button(
                    onClick = {
                        val title = lyricsTitle.trim()
                        if (title.isEmpty() || lyricsLoading) return@Button
                        lyricsLoading = true
                        lyricsError = null
                        lyricsText = null
                        scope.launch {
                            val artists =
                                lyricsArtist.split(",").map { it.trim() }.filter { it.isNotEmpty() }
                            core.fetchLyrics(title, artists).fold(
                                onSuccess = { raw ->
                                    val bundle = runCatching { JSONObject(raw) }.getOrNull()
                                    val payload = bundle?.optJSONObject("lyrics")
                                    val plain = payload?.optString("plain")?.takeIf { it.isNotBlank() }
                                    if (plain != null) {
                                        lyricsText = plain
                                    } else {
                                        val synced = payload?.optJSONArray("synced")
                                        val lines = ArrayList<String>()
                                        if (synced != null) {
                                            for (i in 0 until synced.length()) {
                                                val line = synced.optJSONObject(i)
                                                val text = line?.optString("text").orEmpty()
                                                if (text.isNotBlank()) lines.add(text)
                                            }
                                        }
                                        if (lines.isNotEmpty()) {
                                            lyricsText = lines.joinToString("\n")
                                        } else {
                                            lyricsError =
                                                bundle?.optJSONArray("attempts")?.join("; ")
                                                    ?: "lyrics not found"
                                        }
                                    }
                                },
                                onFailure = { lyricsError = it.message ?: "lyrics failed" },
                            )
                            lyricsLoading = false
                        }
                    },
                    enabled = !lyricsLoading && lyricsTitle.isNotBlank(),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        stringResource(
                            if (lyricsLoading) R.string.tools_loading else R.string.tools_lyrics_action,
                        ),
                    )
                }
                if (lyricsError != null) {
                    ErrorText(stringResource(R.string.error_generic, lyricsError!!))
                }
                if (lyricsText != null) {
                    Text(
                        text = lyricsText!!,
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
            }
        }
        item(key = "tools-storage") {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    text = stringResource(R.string.tools_storage_title),
                    style = MaterialTheme.typography.titleMedium,
                )
                val report = storageReport
                if (storageLoading) {
                    Text(
                        text = stringResource(R.string.tools_loading),
                        style = MaterialTheme.typography.bodySmall,
                    )
                } else if (report != null) {
                    val json = runCatching { JSONObject(report) }.getOrNull()
                    Text(
                        text =
                            stringResource(
                                R.string.tools_storage_summary,
                                json?.optLong("cache_bytes", 0L) ?: 0L,
                                json?.optLong("downloads_bytes", 0L) ?: 0L,
                                json?.optLong("recordings_bytes", 0L) ?: 0L,
                                json?.optJSONArray("entries")?.length() ?: 0,
                            ),
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
                OutlinedButton(
                    onClick = {
                        if (storageLoading) return@OutlinedButton
                        storageLoading = true
                        val root = File(context.filesDir, "storage").apply { mkdirs() }.absolutePath
                        scope.launch {
                            core.storageScan(root, 2uL * 1024uL * 1024uL * 1024uL).fold(
                                onSuccess = { storageReport = it },
                                onFailure = {
                                    storageReport = null
                                    onMessage(it.message ?: "storage scan failed")
                                },
                            )
                            storageLoading = false
                        }
                    },
                    enabled = !storageLoading,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(stringResource(R.string.tools_storage_refresh))
                }
            }
        }
        item(key = "tools-updater") {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    text = stringResource(R.string.tools_updater_title),
                    style = MaterialTheme.typography.titleMedium,
                )
                OutlinedTextField(
                    value = updateRepo,
                    onValueChange = { updateRepo = it },
                    label = { Text(stringResource(R.string.tools_updater_repo_label)) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                Button(
                    onClick = {
                        val repo = updateRepo.trim()
                        if (repo.isEmpty() || updateLoading) return@Button
                        updateLoading = true
                        updateError = null
                        updateText = null
                        updateCheckData = null
                        downloadedUpdate = null
                        scope.launch {
                            core
                                .updaterCheck(
                                    repo = repo,
                                    manifestUrl = null,
                                    currentVersion = appVersion,
                                    platform = "android",
                                ).fold(
                                    onSuccess = { raw ->
                                        val check = parseUpdateCheck(raw)
                                        updateCheckData = check
                                        updateText =
                                            if (check.updateAvailable) {
                                                "Доступно обновление: ${check.latestVersion.orEmpty()} (${check.tag.orEmpty()})"
                                            } else {
                                                "Обновлений нет · ${check.detail}"
                                            }
                                    },
                                    onFailure = { updateError = it.message ?: "update check failed" },
                                )
                            updateLoading = false
                        }
                    },
                    enabled = !updateLoading && updateRepo.isNotBlank(),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        stringResource(
                            if (updateLoading) R.string.tools_loading else R.string.tools_updater_action,
                        ),
                    )
                }
                if (updateError != null) {
                    ErrorText(stringResource(R.string.error_generic, updateError!!))
                }
                if (updateText != null) {
                    Text(text = updateText!!, style = MaterialTheme.typography.bodySmall)
                }
                updateCheckData?.takeIf { it.updateAvailable }?.let { check ->
                    if (!check.changelog.isNullOrBlank()) {
                        Text(
                            check.changelog!!.take(400),
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    val url = check.assetUrl
                    Button(
                        onClick = {
                            if (url.isNullOrBlank() || updateDownloading) return@Button
                            updateDownloading = true
                            updateError = null
                            scope.launch {
                                val fileName = url.substringAfterLast('/').substringBefore('?').ifBlank { "update.apk" }
                                val dest = File(AppDiagnostics.updatesDir(context), fileName)
                                core.updaterDownloadJson(url, check.assetSha256.orEmpty(), dest.absolutePath).fold(
                                    onSuccess = { raw ->
                                        val downloaded = parseUpdateDownload(raw)
                                        downloadedUpdate = downloaded
                                        if (downloaded != null && downloaded.verified) {
                                            AppDiagnostics.installApk(context, File(downloaded.path)).fold(
                                                onSuccess = { onMessage("Установщик открыт") },
                                                onFailure = { onMessage(it.message ?: "install failed") },
                                            )
                                        } else {
                                            onMessage("Загрузка завершена, но SHA-256 не подтверждён")
                                        }
                                    },
                                    onFailure = { updateError = it.message ?: "update download failed" },
                                )
                                updateDownloading = false
                            }
                        },
                        enabled = !updateDownloading && !url.isNullOrBlank(),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(if (updateDownloading) "Загрузка обновления…" else "Скачать и установить APK")
                    }
                    if (url.isNullOrBlank()) {
                        Text(
                            "В релизе нет APK для Android",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    downloadedUpdate?.let { result ->
                        Text(
                            "Файл: ${result.path} · ${formatBytes(
                                result.bytes,
                            )} · SHA: ${if (result.verified) "OK" else "FAIL"}",
                            style = MaterialTheme.typography.labelSmall,
                        )
                        if (result.verified) {
                            OutlinedButton(
                                onClick = {
                                    AppDiagnostics.installApk(context, File(result.path)).fold(
                                        onSuccess = { onMessage("Установщик открыт") },
                                        onFailure = { onMessage(it.message ?: "install failed") },
                                    )
                                },
                                modifier = Modifier.fillMaxWidth(),
                            ) { Text("Открыть установщик") }
                        }
                    }
                }
            }
        }
        item(key = "tools-history") {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    text = stringResource(R.string.tools_history_title),
                    style = MaterialTheme.typography.titleMedium,
                )
                Text(
                    text = stringResource(R.string.tools_history_count, historyCount),
                    style = MaterialTheme.typography.bodySmall,
                )
                recentHistory.forEach { entry ->
                    Text(
                        text = entry,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                OutlinedButton(
                    onClick = { refreshHistory() },
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(stringResource(R.string.tools_history_refresh))
                }
            }
        }
    }
}

@Composable
private fun ErrorText(text: String) {
    Text(
        text = text,
        color = MaterialTheme.colorScheme.error,
        style = MaterialTheme.typography.bodySmall,
    )
}

@Composable
private fun VpnNodesDialog(
    core: OmniCore,
    onDismiss: () -> Unit,
    onMessage: (String) -> Unit,
    onNodesChanged: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var payload by remember { mutableStateOf("") }
    var subscription by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var vpnOnly by remember { mutableStateOf(VpnPreferences.isVpnOnlySelected(context)) }

    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        title = { Text(stringResource(R.string.vpn_nodes_title)) },
        text = {
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                OutlinedButton(
                    enabled = !busy,
                    onClick = {
                        vpnOnly = !vpnOnly
                        VpnPreferences.setVpnOnlySelected(context, vpnOnly)
                        onMessage(
                            if (vpnOnly) {
                                "VPN режим: vpn_only (трафик только через VPN)"
                            } else {
                                "VPN режим: auto (Split-Routing)"
                            },
                        )
                    },
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(if (vpnOnly) "VPN режим: vpn_only" else "VPN режим: auto")
                }
                OutlinedTextField(
                    value = subscription,
                    onValueChange = { subscription = it },
                    label = { Text(stringResource(R.string.vpn_subscription_hint)) },
                    singleLine = true,
                    enabled = !busy,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedButton(
                    onClick = {
                        val url = subscription.trim()
                        if (url.isEmpty() || busy) return@OutlinedButton
                        busy = true
                        scope.launch {
                            core.vpnRefreshNodes(url).fold(
                                onSuccess = { nodes ->
                                    SecureSecretStore.put(context, SECRET_VPN_SUBSCRIPTION, url)
                                    SecureSecretStore.remove(context, SECRET_VPN_NODES)
                                    onMessage(context.getString(R.string.vpn_nodes_loaded, nodes.size))
                                    onNodesChanged()
                                    subscription = ""
                                },
                                onFailure = { error ->
                                    onMessage(
                                        error.message ?: context.getString(R.string.vpn_button_error),
                                    )
                                },
                            )
                            busy = false
                        }
                    },
                    enabled = !busy && subscription.isNotBlank(),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(stringResource(R.string.vpn_load_subscription))
                }
                HorizontalDivider()
                OutlinedTextField(
                    value = payload,
                    onValueChange = { payload = it },
                    label = { Text(stringResource(R.string.vpn_nodes_hint)) },
                    minLines = 3,
                    maxLines = 6,
                    enabled = !busy,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        },
        confirmButton = {
            TextButton(
                onClick = {
                    val raw = payload.trim()
                    if (raw.isEmpty() || busy) return@TextButton
                    busy = true
                    scope.launch {
                        core.vpnSetNodes(raw).fold(
                            onSuccess = { nodes ->
                                SecureSecretStore.put(context, SECRET_VPN_NODES, raw)
                                onMessage(context.getString(R.string.vpn_nodes_loaded, nodes.size))
                                onNodesChanged()
                                payload = ""
                                busy = false
                                onDismiss()
                            },
                            onFailure = { error ->
                                onMessage(
                                    error.message ?: context.getString(R.string.vpn_button_error),
                                )
                                busy = false
                            },
                        )
                    }
                },
                enabled = !busy && payload.isNotBlank(),
            ) {
                Text(stringResource(R.string.vpn_apply_nodes))
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !busy) {
                Text(stringResource(R.string.close))
            }
        },
    )
}

/**
 * Converts a SAF tree document id (`primary:Music/Album`, `1A2B-3C4D:Backup`) into a raw
 * filesystem path that the Rust core scanner can open. Provider-backed trees (cloud, `home:`,
 * etc.) cannot be mapped and return `null`.
 */
private fun resolveTreeUriToPath(uri: Uri): String? {
    return try {
        val documentId = DocumentsContract.getTreeDocumentId(uri)
        val separator = documentId.indexOf(':')
        val volume = if (separator >= 0) documentId.substring(0, separator) else documentId
        val relative = if (separator >= 0) documentId.substring(separator + 1).trim('/') else ""
        val base =
            when {
                volume.equals("primary", ignoreCase = true) ->
                    Environment.getExternalStorageDirectory().absolutePath
                volume.isBlank() || volume.equals("home", ignoreCase = true) -> null
                else -> "/storage/$volume"
            } ?: return null
        if (relative.isEmpty()) base else "$base${File.separator}$relative"
    } catch (_: Exception) {
        null
    }
}
