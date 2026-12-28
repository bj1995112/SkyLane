package com.bj1995112.skylane

import android.content.Context
import java.io.File

/**
 * Boot-recovery state shared between Flutter (via KernelChannel),
 * the VPN service and BootReceiver, which runs without Flutter.
 *
 * The last successfully handed-to-kernel config is kept in
 * filesDir so a reboot (or Android Always-on VPN starting the
 * service with a null intent) can restart the exact same tunnel
 * without the Dart side. `wasConnected` is set on every accepted
 * start (including hot reloads) and cleared on an explicit stop,
 * so boot recovery only resumes a tunnel the user left running —
 * combined with the autoConnectOnBoot setting synced from Dart.
 */
object BootState {
    private const val PREFS = "skylane_boot"
    private const val KEY_AUTO_CONNECT = "autoConnectOnBoot"
    private const val KEY_KILL_SWITCH = "killSwitchEnabled"
    private const val KEY_WAS_CONNECTED = "wasConnected"
    private const val KEY_PROFILE_NAME = "profileName"
    private const val CONFIG_FILE = "boot_config.json"

    private fun prefs(context: Context) =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun syncSettings(
        context: Context,
        autoConnectOnBoot: Boolean,
        killSwitchEnabled: Boolean,
    ) {
        prefs(context).edit()
            .putBoolean(KEY_AUTO_CONNECT, autoConnectOnBoot)
            .putBoolean(KEY_KILL_SWITCH, killSwitchEnabled)
            .apply()
    }

    fun autoConnectOnBoot(context: Context): Boolean =
        prefs(context).getBoolean(KEY_AUTO_CONNECT, false)

    fun killSwitchEnabled(context: Context): Boolean =
        prefs(context).getBoolean(KEY_KILL_SWITCH, true)

    fun wasConnected(context: Context): Boolean =
        prefs(context).getBoolean(KEY_WAS_CONNECTED, false)

    fun profileName(context: Context): String? =
        prefs(context).getString(KEY_PROFILE_NAME, null)

    /** Persist config + mark connected. Called on accepted start. */
    fun saveRunningConfig(context: Context, configJson: String, profileName: String?) {
        try {
            val tmp = File(context.filesDir, "$CONFIG_FILE.tmp")
            tmp.writeText(configJson)
            tmp.renameTo(File(context.filesDir, CONFIG_FILE))
        } catch (_: Exception) {
            // Boot recovery is best-effort; never break a live start.
        }
        prefs(context).edit()
            .putBoolean(KEY_WAS_CONNECTED, true)
            .putString(KEY_PROFILE_NAME, profileName)
            .apply()
    }

    /** Explicit user stop: do not resurrect on next boot. */
    fun markStopped(context: Context) {
        prefs(context).edit().putBoolean(KEY_WAS_CONNECTED, false).apply()
    }

    fun savedConfig(context: Context): String? = try {
        val file = File(context.filesDir, CONFIG_FILE)
        if (file.exists()) file.readText().takeIf { it.isNotBlank() } else null
    } catch (_: Exception) {
        null
    }

    /** Whether boot recovery should attempt a restart right now. */
    fun shouldAutoConnect(context: Context): Boolean =
        autoConnectOnBoot(context) && wasConnected(context) &&
            savedConfig(context) != null
}
