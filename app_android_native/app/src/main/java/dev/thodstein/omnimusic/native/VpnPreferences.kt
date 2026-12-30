package dev.thodstein.omnimusic.native

import android.content.Context

/** User preference for requiring the in-app VPN for network playback (`vpn_only`). */
internal object VpnPreferences {
    private const val PREFS_NAME = "omnimusic_native_vpn"
    private const val KEY_VPN_ONLY = "vpn_only"

    fun isVpnOnlySelected(context: Context): Boolean =
        context.applicationContext
            .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getBoolean(KEY_VPN_ONLY, false)

    fun setVpnOnlySelected(
        context: Context,
        enabled: Boolean,
    ) {
        context.applicationContext
            .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_VPN_ONLY, enabled)
            .apply()
    }
}
