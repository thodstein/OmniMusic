package dev.thodstein.omnimusic.native

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File
import java.io.PrintWriter
import java.io.StringWriter
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Version, crash log and APK install helpers for the native client. */
internal object AppDiagnostics {
    const val UPDATE_AUTHORITY = "dev.thodstein.omnimusic.native.updates"
    private const val CRASH_FILE = "crash-last.log"

    @Volatile
    private var crashHandlerInstalled = false

    fun versionName(context: Context): String =
        runCatching {
            val info = context.applicationContext.packageManager.getPackageInfo(context.packageName, 0)
            info.versionName ?: "0.0.0"
        }.getOrDefault("0.0.0")

    fun installCrashHandler(context: Context) {
        if (crashHandlerInstalled) return
        synchronized(this) {
            if (crashHandlerInstalled) return
            crashHandlerInstalled = true
        }
        val appContext = context.applicationContext
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, throwable ->
            runCatching {
                val stamp = SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US).format(Date())
                val writer = StringWriter()
                throwable.printStackTrace(PrintWriter(writer))
                val body =
                    "time=$stamp\nthread=${thread.name}\napp=${versionName(appContext)}\n$writer"
                File(appContext.filesDir, CRASH_FILE).writeText(body, Charsets.UTF_8)
            }
            previous?.uncaughtException(thread, throwable)
        }
    }

    fun readCrashInfo(context: Context): String? {
        val file = File(context.applicationContext.filesDir, CRASH_FILE)
        if (!file.isFile) return null
        return runCatching { file.readText(Charsets.UTF_8) }.getOrNull()
    }

    fun clearCrashInfo(context: Context) {
        runCatching { File(context.applicationContext.filesDir, CRASH_FILE).delete() }
    }

    fun updatesDir(context: Context): File = File(context.applicationContext.filesDir, "updates").apply { mkdirs() }

    /** Starts the system package installer for a verified APK stored in internal updates dir. */
    fun installApk(
        context: Context,
        apk: File,
    ): Result<Unit> {
        val appContext = context.applicationContext
        if (!apk.isFile) return Result.failure(IllegalArgumentException("APK не найден: ${apk.name}"))
        if (Build.VERSION.SDK_INT >= 26 && !appContext.packageManager.canRequestPackageInstalls()) {
            runCatching {
                val intent =
                    Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES).setData(
                        Uri.parse("package:${appContext.packageName}"),
                    )
                appContext.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
            return Result.failure(
                IllegalStateException("Разрешите установку приложений из этого приложения и повторите"),
            )
        }
        return runCatching {
            val uri = FileProvider.getUriForFile(appContext, UPDATE_AUTHORITY, apk)
            val intent =
                Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, "application/vnd.android.package-archive")
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            appContext.startActivity(intent)
            Unit
        }
    }
}
