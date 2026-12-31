package dev.thodstein.omnimusic.native

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Re-arms every enabled alarm stored in [OmniDatabase] after a reboot or an app update
 * (`BOOT_COMPLETED`, `LOCKED_BOOT_COMPLETED`, `MY_PACKAGE_REPLACED`).
 *
 * `AlarmManager` alarms do not survive reboots or package replacement, so without this receiver
 * they would silently stop firing. Alarms live in credential-protected storage, therefore
 * `LOCKED_BOOT_COMPLETED` (direct boot) resolves no rows and simply does nothing; the follow-up
 * `BOOT_COMPLETED` after the first unlock performs the actual reschedule.
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(
        context: Context,
        intent: Intent,
    ) {
        val action = intent.action ?: return
        if (action !in HANDLED_ACTIONS) return
        val appContext = context.applicationContext
        val alarms =
            runCatching { OmniDatabase.get(appContext).listAlarms() }.getOrDefault(emptyList())
        if (alarms.isEmpty()) return
        AlarmScheduler.rescheduleAll(appContext, alarms)
    }

    companion object {
        private val HANDLED_ACTIONS =
            setOf(
                Intent.ACTION_BOOT_COMPLETED,
                Intent.ACTION_LOCKED_BOOT_COMPLETED,
                Intent.ACTION_MY_PACKAGE_REPLACED,
            )
    }
}
