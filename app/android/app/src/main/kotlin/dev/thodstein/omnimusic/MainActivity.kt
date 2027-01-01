package dev.thodstein.omnimusic

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.UiModeManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.content.res.Configuration
import android.graphics.drawable.Icon
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.webkit.CookieManager
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File

/**
 * Extends [AudioServiceActivity] so the visible Flutter engine is the same engine used by
 * `audio_service` (MediaBrowserService / MediaSession / media notification). Extending plain
 * `FlutterActivity` makes audio_service spawn a second engine running `main()` and reject the
 * UI engine with "Activity class declared in AndroidManifest.xml is wrong".
 */
class MainActivity : AudioServiceActivity() {
    private val channelName = "dev.thodstein.omnimusic/native"
    private val cookieChannelName = "dev.thodstein.omnimusic/cookies"
    private var deepLinkSink: EventChannel.EventSink? = null
    private var proximitySink: EventChannel.EventSink? = null
    private var shakeSink: EventChannel.EventSink? = null
    private var lastShakeMs = 0L
    private var lastAccel = FloatArray(3)
    private var sensorManager: SensorManager? = null
    private var volumeReceiver: BroadcastReceiver? = null

    companion object {
        private const val NOTIFICATION_PERMISSION_REQUEST = 4101
    }

    private val proximityListener =
        object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) {
                val sensor = event.sensor
                val near = event.values.isNotEmpty() && event.values[0] < sensor.maximumRange * 0.5f
                proximitySink?.success(near)
            }

            override fun onAccuracyChanged(
                sensor: Sensor?,
                accuracy: Int,
            ) {}
        }

    private val shakeListener =
        object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) {
                if (event.values.size < 3) return
                val x = event.values[0]
                val y = event.values[1]
                val z = event.values[2]
                val dx = x - lastAccel[0]
                val dy = y - lastAccel[1]
                val dz = z - lastAccel[2]
                lastAccel[0] = x
                lastAccel[1] = y
                lastAccel[2] = z
                val delta = kotlin.math.sqrt(dx * dx + dy * dy + dz * dz)
                val now = System.currentTimeMillis()
                if (delta > 14f && now - lastShakeMs > 800) {
                    lastShakeMs = now
                    shakeSink?.success(null)
                }
            }

            override fun onAccuracyChanged(
                sensor: Sensor?,
                accuracy: Int,
            ) {}
        }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        // Cookie bridge for the account WebView logins (Deezer/Spotify/YouTube Music): the
        // Flutter layer polls the cookie header after the user signs in. Values never leave
        // the device and are never logged.
        MethodChannel(messenger, cookieChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "getCookies" -> result.success(readWebViewCookies(call.argument<String>("url")))
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, channelName).setMethodCallHandler { call, result ->
            when (call.method) {
                // Native glue for the prebuilt sing-box sidecar: the Flutter layer passes this path
                // to the Rust vpn_engine. The binary listens only on 127.0.0.1:<port> (no VpnService).
                "nativeLibraryDir" -> result.success(applicationInfo.nativeLibraryDir)
                "requestNotificationPermission" -> {
                    if (Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
                        android.content.pm.PackageManager.PERMISSION_GRANTED
                    ) {
                        requestPermissions(
                            arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),
                            NOTIFICATION_PERMISSION_REQUEST,
                        )
                        result.success(false)
                    } else {
                        result.success(true)
                    }
                }
                "isGmsAvailable" -> {
                    val hasGms =
                        try {
                            applicationContext.packageManager.getPackageInfo("com.google.android.gms", 0)
                            true
                        } catch (_: Exception) {
                            false
                        }
                    result.success(hasGms)
                }
                "applicationInfo" -> result.success(applicationInfo.packageName)
                "initialDeepLink" -> {
                    val data = intent?.dataString
                    result.success(if (data != null && data.startsWith("omnimusic://")) data else null)
                }
                "updateWidget" -> {
                    val title = call.argument<String>("title") ?: "OmniMusic"
                    val artist = call.argument<String>("artist") ?: ""
                    val playing = call.argument<Boolean>("playing") ?: false
                    val prefs = getSharedPreferences(OmniWidgetProvider.PREFS, Context.MODE_PRIVATE)
                    prefs
                        .edit()
                        .putString("title", title)
                        .putString("artist", artist)
                        .putBoolean("playing", playing)
                        .apply()
                    OmniWidgetProvider.updateAll(this)
                    result.success(null)
                }
                "setDynamicShortcuts" -> {
                    try {
                        val raw = call.arguments as? List<*>
                        val shortcuts = mutableListOf<ShortcutInfo>()
                        if (raw != null) {
                            raw.forEachIndexed { index, item ->
                                val map = item as? Map<*, *> ?: return@forEachIndexed
                                val id = map["id"]?.toString() ?: "shortcut-$index"
                                val shortLabel = map["shortLabel"]?.toString() ?: "OmniMusic"
                                val longLabel = map["longLabel"]?.toString() ?: shortLabel
                                val link = map["deepLink"]?.toString() ?: "omnimusic://wave"
                                val intent = Intent(Intent.ACTION_VIEW, Uri.parse(link), this, MainActivity::class.java)
                                val builder =
                                    ShortcutInfo
                                        .Builder(this, id)
                                        .setShortLabel(shortLabel)
                                        .setLongLabel(longLabel)
                                        .setIcon(Icon.createWithResource(this, R.mipmap.ic_launcher))
                                        .setIntent(intent)
                                if (Build.VERSION.SDK_INT >= 29) {
                                    builder.setLongLabel(longLabel)
                                }
                                shortcuts.add(builder.build())
                            }
                        }
                        if (shortcuts.isNotEmpty()) {
                            val manager = getSystemService(ShortcutManager::class.java)
                            manager.dynamicShortcuts = shortcuts
                        }
                        result.success(null)
                    } catch (error: Exception) {
                        result.error("shortcuts", error.message, null)
                    }
                }
                "scheduleAlarm" -> {
                    try {
                        val id = call.argument<String>("id") ?: "alarm"
                        val label = call.argument<String>("label") ?: "Будильник"
                        val hour = call.argument<Int>("hour") ?: 7
                        val minute = call.argument<Int>("minute") ?: 0
                        val daysMask = call.argument<Int>("daysMask") ?: 127
                        val payload = call.argument<String>("payload") ?: ""
                        AlarmScheduler.schedule(this, id, label, hour, minute, daysMask, payload)
                        result.success(null)
                    } catch (error: Exception) {
                        result.error("alarm", error.message, null)
                    }
                }
                "cancelAlarm" -> {
                    val id = call.argument<String>("id") ?: "alarm"
                    AlarmScheduler.cancel(this, id)
                    result.success(null)
                }
                "enterPictureInPicture" -> {
                    if (Build.VERSION.SDK_INT >= 26) {
                        try {
                            enterPictureInPictureMode(
                                android.app.PictureInPictureParams
                                    .Builder()
                                    .build(),
                            )
                            result.success(true)
                        } catch (error: Exception) {
                            result.error("pip", error.message, null)
                        }
                    } else {
                        result.success(false)
                    }
                }
                "isCarMode" -> {
                    val ui = getSystemService(UiModeManager::class.java)
                    result.success(ui.currentModeType == Configuration.UI_MODE_TYPE_CAR)
                }
                "setVolumeKeyControls" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    setVolumeKeyReceiver(enabled)
                    result.success(null)
                }
                "cacheArtwork" -> {
                    try {
                        val id = (call.argument<String>("id") ?: "cover").replace(Regex("[^a-zA-Z0-9._-]"), "_")
                        val bytes = call.argument<ByteArray>("bytes")
                        if (bytes == null || bytes.isEmpty() || bytes.size > 8 * 1024 * 1024) {
                            result.success(null)
                        } else {
                            val dir = File(filesDir, "artwork")
                            if (!dir.exists()) dir.mkdirs()
                            val file = File(dir, id)
                            file.writeBytes(bytes)
                            result.success("content://${ArtworkProvider.AUTHORITY}/$id")
                        }
                    } catch (error: Exception) {
                        result.error("artwork", error.message, null)
                    }
                }
                "installUpdate" -> {
                    try {
                        val path = call.argument<String>("path")
                        val file = if (path.isNullOrBlank()) null else File(path)
                        if (file == null || !file.isFile) {
                            result.error("update", "update package not found: $path", null)
                        } else if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
                            // The system requires the user to allow installing from this app once.
                            result.success("permission_required")
                        } else {
                            val uri =
                                FileProvider.getUriForFile(
                                    this,
                                    "$packageName.updates",
                                    file,
                                )
                            val intent =
                                Intent(Intent.ACTION_VIEW).apply {
                                    setDataAndType(uri, "application/vnd.android.package-archive")
                                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                            startActivity(intent)
                            result.success("started")
                        }
                    } catch (error: Exception) {
                        result.error("update", error.message, null)
                    }
                }
                "openInstallPermissionSettings" -> {
                    if (Build.VERSION.SDK_INT >= 26) {
                        try {
                            val intent =
                                Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName"),
                                ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                            startActivity(intent)
                        } catch (_: Exception) {
                            // Some OEMs expose a different settings screen; the user can grant it manually.
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(messenger, "dev.thodstein.omnimusic/deeplinks").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(
                    arguments: Any?,
                    events: EventChannel.EventSink?,
                ) {
                    deepLinkSink = events
                }

                override fun onCancel(arguments: Any?) {
                    deepLinkSink = null
                }
            },
        )
        EventChannel(messenger, "dev.thodstein.omnimusic/proximity").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(
                    arguments: Any?,
                    events: EventChannel.EventSink?,
                ) {
                    proximitySink = events
                    val sm = getSystemService(Context.SENSOR_SERVICE) as SensorManager
                    sensorManager = sm
                    val proximity = sm.getDefaultSensor(Sensor.TYPE_PROXIMITY)
                    if (proximity != null) {
                        sm.registerListener(proximityListener, proximity, SensorManager.SENSOR_DELAY_NORMAL)
                    }
                }

                override fun onCancel(arguments: Any?) {
                    proximitySink = null
                    sensorManager?.unregisterListener(proximityListener)
                }
            },
        )
        EventChannel(messenger, "dev.thodstein.omnimusic/shake").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(
                    arguments: Any?,
                    events: EventChannel.EventSink?,
                ) {
                    shakeSink = events
                    val sm = getSystemService(Context.SENSOR_SERVICE) as SensorManager
                    sensorManager = sm
                    val accel = sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
                    if (accel != null) {
                        sm.registerListener(shakeListener, accel, SensorManager.SENSOR_DELAY_UI)
                    }
                }

                override fun onCancel(arguments: Any?) {
                    shakeSink = null
                    sensorManager?.unregisterListener(shakeListener)
                }
            },
        )
    }

    /**
     * Returns the WebView cookie header for [url] (or `null`) so the Flutter login pages can
     * capture service cookies. Flushes pending Set-Cookie writes first; never throws and
     * never logs cookie values.
     */
    private fun readWebViewCookies(url: String?): String? {
        if (url.isNullOrBlank()) return null
        return try {
            val manager = CookieManager.getInstance()
            val cookies = manager.getCookie(url)
            manager.flush()
            cookies
        } catch (_: Exception) {
            null
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val data = intent.dataString
        if (data != null && data.startsWith("omnimusic://")) {
            deepLinkSink?.success(data)
        }
    }

    private fun setVolumeKeyReceiver(enabled: Boolean) {
        volumeReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (_: Exception) {
            }
        }
        volumeReceiver = null
        if (!enabled) return
        val receiver =
            object : BroadcastReceiver() {
                override fun onReceive(
                    context: Context?,
                    intent: Intent?,
                ) {
                    if (intent?.action != "android.media.VOLUME_CHANGED_ACTION") return
                    val power = getSystemService(PowerManager::class.java)
                    if (power.isInteractive) return
                    val stream = intent.getIntExtra("android.media.EXTRA_VOLUME_STREAM_TYPE", -1)
                    if (stream != AudioManager.STREAM_MUSIC) return
                    val prev = intent.getIntExtra("android.media.EXTRA_VOLUME_STREAM_VALUE", -1)
                    val old = intent.getIntExtra("android.media.EXTRA_PREV_VOLUME_STREAM_VALUE", -1)
                    if (prev == old) return
                    val audio = getSystemService(AudioManager::class.java)
                    val key =
                        if (prev > old) {
                            android.view.KeyEvent.KEYCODE_MEDIA_NEXT
                        } else {
                            android.view.KeyEvent.KEYCODE_MEDIA_PREVIOUS
                        }
                    audio.dispatchMediaKeyEvent(android.view.KeyEvent(android.view.KeyEvent.ACTION_DOWN, key))
                    audio.dispatchMediaKeyEvent(android.view.KeyEvent(android.view.KeyEvent.ACTION_UP, key))
                }
            }
        try {
            val filter = IntentFilter("android.media.VOLUME_CHANGED_ACTION")
            if (Build.VERSION.SDK_INT >= 33) {
                registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(receiver, filter)
            }
            volumeReceiver = receiver
        } catch (_: Exception) {
        }
    }

    override fun onDestroy() {
        setVolumeKeyReceiver(false)
        sensorManager?.unregisterListener(proximityListener)
        sensorManager?.unregisterListener(shakeListener)
        proximitySink = null
        shakeSink = null
        deepLinkSink = null
        super.onDestroy()
    }
}

/** Schedules native GMS-free alarms via AlarmManager and reschedules recurring weekdays. */
object AlarmScheduler {
    const val PREFS = "omni_alarms"
    const val CHANNEL_ID = "dev.thodstein.omnimusic.alarm"

    fun schedule(
        context: Context,
        id: String,
        label: String,
        hour: Int,
        minute: Int,
        daysMask: Int,
        payload: String,
    ) {
        ensureChannel(context)
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        prefs
            .edit()
            .putString(
                "alarm_$id",
                JSONObject()
                    .apply {
                        put("id", id)
                        put("label", label)
                        put("hour", hour)
                        put("minute", minute)
                        put("daysMask", daysMask)
                        put("payload", payload)
                    }.toString(),
            ).apply()
        val trigger = nextTriggerMs(hour, minute, daysMask)
        val alarmManager = context.getSystemService(AlarmManager::class.java)
        val pending = pendingIntent(context, id, label, payload, AlarmReceiver::class.java)
        try {
            if (Build.VERSION.SDK_INT >= 31 && alarmManager.canScheduleExactAlarms()) {
                alarmManager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, trigger, pending)
            } else if (Build.VERSION.SDK_INT >= 23) {
                alarmManager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, trigger, pending)
            } else {
                alarmManager.set(AlarmManager.RTC_WAKEUP, trigger, pending)
            }
        } catch (_: SecurityException) {
            alarmManager.set(AlarmManager.RTC_WAKEUP, trigger, pending)
        }
    }

    fun cancel(
        context: Context,
        id: String,
    ) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        prefs.edit().remove("alarm_$id").apply()
        val alarmManager = context.getSystemService(AlarmManager::class.java)
        val pending = pendingIntent(context, id, "Будильник", "", AlarmReceiver::class.java)
        alarmManager.cancel(pending)
    }

    private fun pendingIntent(
        context: Context,
        id: String,
        label: String,
        payload: String,
        target: Class<*>,
    ): PendingIntent {
        val intent =
            Intent(context, target).apply {
                action = "dev.thodstein.omnimusic.ALARM_FIRED"
                putExtra("id", id)
                putExtra("label", label)
                putExtra("payload", payload)
            }
        return PendingIntent.getBroadcast(
            context,
            id.hashCode(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    fun rescheduleNext(
        context: Context,
        id: String,
    ) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val raw = prefs.getString("alarm_$id", null) ?: return
        val json = JSONObject(raw)
        schedule(
            context,
            id,
            json.optString("label", "Будильник"),
            json.optInt("hour", 7),
            json.optInt("minute", 0),
            json.optInt("daysMask", 127),
            json.optString("payload", ""),
        )
    }

    private fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT >= 26) {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (manager.getNotificationChannel(CHANNEL_ID) == null) {
                manager.createNotificationChannel(
                    NotificationChannel(
                        CHANNEL_ID,
                        "OmniMusic alarms",
                        NotificationManager.IMPORTANCE_HIGH,
                    ),
                )
            }
        }
    }

    /** daysMask uses Dart weekday bits: bit 0 = Sunday, bit 1 = Monday, ... bit 6 = Saturday. */
    fun nextTriggerMs(
        hour: Int,
        minute: Int,
        daysMask: Int,
    ): Long {
        val now = java.util.Calendar.getInstance()
        val best = java.util.Calendar.getInstance()
        var bestTime = Long.MAX_VALUE
        for (dayOffset in 0..7) {
            val candidate = java.util.Calendar.getInstance()
            candidate.timeInMillis = now.timeInMillis
            candidate.add(java.util.Calendar.DAY_OF_YEAR, dayOffset)
            candidate.set(java.util.Calendar.HOUR_OF_DAY, hour)
            candidate.set(java.util.Calendar.MINUTE, minute)
            candidate.set(java.util.Calendar.SECOND, 0)
            candidate.set(java.util.Calendar.MILLISECOND, 0)
            if (candidate.timeInMillis <= now.timeInMillis + 1000) {
                candidate.add(java.util.Calendar.DAY_OF_YEAR, 1)
            }
            val calDow = candidate.get(java.util.Calendar.DAY_OF_WEEK) // 1=Sun..7=Sat
            val bit = (calDow - 1) % 7 // 0=Sun, 1=Mon ... 6=Sat
            if ((daysMask and (1 shl bit)) != 0 && candidate.timeInMillis < bestTime) {
                bestTime = candidate.timeInMillis
                best.timeInMillis = candidate.timeInMillis
            }
        }
        return if (bestTime == Long.MAX_VALUE) now.timeInMillis + 60_000L else bestTime
    }

    fun pendingIntentFor(
        context: Context,
        id: String,
        label: String,
        payload: String,
    ): PendingIntent = pendingIntent(context, id, label, payload, AlarmReceiver::class.java)
}
