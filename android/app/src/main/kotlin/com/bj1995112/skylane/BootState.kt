package com.bj1995112.skylane

import android.content.Context
import java.io.File

/**
 * Boot-recovery state shared between Flutter (via KernelChannel),
 * the VPN service and BootReceiver, which runs without Flutter.
 *
 * Two configs are kept in filesDir:
 *  - candidate: the newest config handed to the kernel, not yet
 *    proven. Written on every accepted start request.
 *  - last-known-good ([CONFIG_FILE]): only promoted after
 *    startOrReloadService actually returns and the kernel reports
 *    running. Boot recovery / Always-on VPN resume this one, and a
 *    candidate that fails to start rolls back to it instead of
 *    boot-looping on a broken config (previously the candidate
 *    overwrote the good config before the kernel even saw it).
 * `wasConnected` is set on every accepted start (including hot
 * reloads) and cleared on an explicit stop, so boot recovery only
 * resumes a tunnel the user left running — combined with the
 * autoConnectOnBoot setting synced from Dart.
 *
 * Auto-restart attempts (kernel crash self-healing) are also
 * persisted here so a native crash that kills the whole process
 * still counts against the restart budget after the sticky
 * service comes back; the budget resets after a stable run.
 */
object BootState {
    private const val PREFS = "skylane_boot"
    private const val KEY_AUTO_CONNECT = "autoConnectOnBoot"
    private const val KEY_KILL_SWITCH = "killSwitchEnabled"
    private const val KEY_WAS_CONNECTED = "wasConnected"
    private const val KEY_PROFILE_NAME = "profileName"
    private const val KEY_GOOD_PROFILE_NAME = "goodProfileName"
    private const val KEY_RESTART_ATTEMPTS = "restartAttempts"
    private const val KEY_RESTART_WINDOW_START = "restartWindowStartMs"
    private const val CONFIG_FILE = "boot_config.json"
    private const val CANDIDATE_FILE = "candidate_config.json"

    /** Auto-restart budget: at most this many restarts per window. */
    const val MAX_RESTART_ATTEMPTS = 3
    const val RESTART_WINDOW_MS = 10 * 60 * 1000L

    /** Backoff before restart attempt 1/2/3. */
    val RESTART_BACKOFF_MS = longArrayOf(2_000L, 5_000L, 15_000L)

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

    private fun writeAtomically(context: Context, name: String, text: String) {
        try {
            val tmp = File(context.filesDir, "$name.tmp")
            tmp.writeText(text)
            tmp.renameTo(File(context.filesDir, name))
        } catch (_: Exception) {
            // Boot recovery is best-effort; never break a live start.
        }
    }

    private fun readConfig(context: Context, name: String): String? = try {
        val file = File(context.filesDir, name)
        if (file.exists()) file.readText().takeIf { it.isNotBlank() } else null
    } catch (_: Exception) {
        null
    }

    /**
     * Persist a not-yet-proven config + mark connected. Called on
     * accepted start request; the last-known-good config is left
     * untouched until [promoteToKnownGood].
     */
    fun saveCandidateConfig(context: Context, configJson: String, profileName: String?) {
        writeAtomically(context, CANDIDATE_FILE, configJson)
        prefs(context).edit()
            .putBoolean(KEY_WAS_CONNECTED, true)
            .putString(KEY_PROFILE_NAME, profileName)
            .apply()
    }

    /**
     * The kernel is running with [configJson]: promote it to
     * last-known-good so boot recovery and start-failure rollback
     * use exactly this config.
     */
    fun promoteToKnownGood(context: Context, configJson: String, profileName: String?) {
        writeAtomically(context, CONFIG_FILE, configJson)
        prefs(context).edit()
            .putBoolean(KEY_WAS_CONNECTED, true)
            .putString(KEY_PROFILE_NAME, profileName)
            .putString(KEY_GOOD_PROFILE_NAME, profileName)
            .apply()
    }

    /** Profile name of the last-known-good config, for rollback UI. */
    fun knownGoodProfileName(context: Context): String? =
        prefs(context).getString(KEY_GOOD_PROFILE_NAME, null)
            ?: profileName(context)

    /**
     * Consume one auto-restart attempt. Returns the backoff delay
     * before restarting, or null when the budget for the current
     * window is exhausted (caller must give up and surface error).
     */
    fun consumeRestartAttempt(context: Context): Long? {
        val now = System.currentTimeMillis()
        val prefs = prefs(context)
        var windowStart = prefs.getLong(KEY_RESTART_WINDOW_START, 0L)
        var attempts = prefs.getInt(KEY_RESTART_ATTEMPTS, 0)
        if (now - windowStart > RESTART_WINDOW_MS) {
            windowStart = now
            attempts = 0
        }
        if (attempts >= MAX_RESTART_ATTEMPTS) {
            prefs.edit()
                .putLong(KEY_RESTART_WINDOW_START, windowStart)
                .putInt(KEY_RESTART_ATTEMPTS, attempts)
                .apply()
            return null
        }
        prefs.edit()
            .putLong(KEY_RESTART_WINDOW_START, windowStart)
            .putInt(KEY_RESTART_ATTEMPTS, attempts + 1)
            .apply()
        return RESTART_BACKOFF_MS[attempts.coerceAtMost(RESTART_BACKOFF_MS.lastIndex)]
    }

    /** Stable run achieved (or explicit user stop): reset budget. */
    fun resetRestartAttempts(context: Context) {
        prefs(context).edit()
            .putInt(KEY_RESTART_ATTEMPTS, 0)
            .putLong(KEY_RESTART_WINDOW_START, 0L)
            .apply()
    }

    /** Explicit user stop: do not resurrect, reset restart budget. */
    fun markStopped(context: Context) {
        prefs(context).edit().putBoolean(KEY_WAS_CONNECTED, false).apply()
        resetRestartAttempts(context)
    }

    /** Last-known-good config (proven running), never a candidate. */
    fun savedConfig(context: Context): String? = readConfig(context, CONFIG_FILE)

    /** Whether boot recovery should attempt a restart right now. */
    fun shouldAutoConnect(context: Context): Boolean =
        autoConnectOnBoot(context) && wasConnected(context) &&
            savedConfig(context) != null
}
