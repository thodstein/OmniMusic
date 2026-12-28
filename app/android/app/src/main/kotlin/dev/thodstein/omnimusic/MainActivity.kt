package dev.thodstein.omnimusic

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "dev.thodstein.omnimusic/native"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).setMethodCallHandler { call, result ->
            when (call.method) {
                // Native glue for the prebuilt sing-box sidecar: the Flutter layer passes this path
                // to the Rust vpn_engine. The binary listens only on 127.0.0.1:<port> (no VpnService).
                "nativeLibraryDir" -> result.success(applicationInfo.nativeLibraryDir)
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
                else -> result.notImplemented()
            }
        }
    }
}
