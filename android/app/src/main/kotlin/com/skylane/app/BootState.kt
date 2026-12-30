package com.skylane.app

import android.content.Context
import java.io.File
import java.io.FileOutputStream
import java.util.UUID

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
    // All writes use commit(), not apply(): these are infrequent
    // lifecycle transitions that must survive immediate process
    // death / reboot (an async apply() could lose wasConnected
    // after an explicit stop, or a restart-attempt increment
    // after a native crash, defeating both guards).
    private const val PREFS = "skylane_boot"
    private const val KEY_AUTO_CONNECT = "autoConnectOnBoot"
    private const val KEY_KILL_SWITCH = "killSwitchEnabled"
    private const val KEY_WAS_CONNECTED = "wasConnected"
    private const val KEY_PROFILE_NAME = "profileName"
    private const val KEY_GOOD_PROFILE_NAME = "goodProfileName"
    private const val KEY_EXIT_NAME = "exitName"
    private const val KEY_MODE_LABEL = "modeLabel"
    private const val KEY_RESTART_ATTEMPTS = "restartAttempts"
    private const val KEY_RESTART_WINDOW_START = "restartWindowStartMs"
    private const val CONFIG_FILE = "boot_config.json"
    private const val CANDIDATE_FILE = "candidate_config.json"
    private const val PENDING_PREFIX = "pending_start_"
    private const val PENDING_SUFFIX = ".json"
    private val PENDING_TOKEN = Regex("[A-Za-z0-9-]{8,64}")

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
            .commit()
    }

    fun autoConnectOnBoot(context: Context): Boolean =
        prefs(context).getBoolean(KEY_AUTO_CONNECT, false)

    fun killSwitchEnabled(context: Context): Boolean =
        prefs(context).getBoolean(KEY_KILL_SWITCH, true)

    fun wasConnected(context: Context): Boolean =
        prefs(context).getBoolean(KEY_WAS_CONNECTED, false)

    fun profileName(context: Context): String? =
        prefs(context).getString(KEY_PROFILE_NAME, null)

    /** Notification / QS-tile labels persisted with the config
     *  so boot, QS-tile and shortcut restarts (no Flutter) can
     *  show 出口 / 模式 without recompiling anything. */
    fun exitName(context: Context): String? =
        prefs(context).getString(KEY_EXIT_NAME, null)

    fun modeLabel(context: Context): String? =
        prefs(context).getString(KEY_MODE_LABEL, null)

    /** Persist fresh 出口/模式 labels (exit re-picked while
     *  running) so QS-tile / boot restarts name the same exit
     *  the notification last showed. Null keeps the old value. */
    fun updateLabels(
        context: Context,
        profileName: String?,
        exitName: String?,
        modeLabel: String?,
    ) {
        prefs(context).edit()
            .putString(KEY_PROFILE_NAME, profileName ?: profileName(context))
            .putString(KEY_EXIT_NAME, exitName ?: exitName(context))
            .putString(KEY_MODE_LABEL, modeLabel ?: modeLabel(context))
            .commit()
    }

    /**
     * Write [text] to filesDir/[name] atomically: unique temp file
     * (concurrent writers must not share one), fsync, rename.
     * Returns false on failure; boot-recovery callers ignore it
     * (best-effort), the pending-start handoff must not.
     */
    private fun writeAtomically(
        context: Context,
        name: String,
        text: String,
    ): Boolean {
        val tmp = File(
            context.filesDir,
            "$name.${System.nanoTime()}.tmp",
        )
        return try {
            FileOutputStream(tmp).use { out ->
                out.write(text.toByteArray(Charsets.UTF_8))
                out.fd.sync()
            }
            if (!tmp.renameTo(File(context.filesDir, name))) {
                tmp.delete()
                false
            } else {
                true
            }
        } catch (_: Exception) {
            try { tmp.delete() } catch (_: Exception) {}
            false
        }
    }

    /**
     * Hand a start config to the VPN service through a file
     * instead of an Intent extra: a compiled config with many
     * nodes easily exceeds the ~1 MB Binder transaction limit
     * shared by all in-flight intents, and startForegroundService
     * then throws TransactionTooLargeException. The Intent now
     * carries only the returned token; the service reads and
     * deletes the file via [consumePendingStartConfig]. Each
     * request gets its own file so rapid start/reload requests
     * cannot read each other's (or a half-written) config.
     * Returns null when the write failed — the caller must
     * surface that instead of falling back to the Intent extra.
     */
    fun savePendingStartConfig(context: Context, configJson: String): String? {
        pruneStalePendingConfigs(context)
        val token = UUID.randomUUID().toString()
        val name = PENDING_PREFIX + token + PENDING_SUFFIX
        return if (writeAtomically(context, name, configJson)) token else null
    }

    /**
     * Read and delete the pending config for [token]. Null when
     * the token is malformed (never let it escape filesDir), the
     * file is gone, or it is blank.
     */
    fun consumePendingStartConfig(context: Context, token: String?): String? {
        if (token == null || !PENDING_TOKEN.matches(token)) return null
        val file = File(
            context.filesDir,
            PENDING_PREFIX + token + PENDING_SUFFIX,
        )
        return try {
            if (!file.exists()) {
                null
            } else {
                val text = file.readText()
                file.delete()
                text.takeIf { it.isNotBlank() }
            }
        } catch (_: Exception) {
            null
        }
    }

    /** Drop pending files a dead process never consumed. */
    private fun pruneStalePendingConfigs(context: Context) {
        try {
            val cutoff = System.currentTimeMillis() - 60 * 60 * 1000L
            context.filesDir.listFiles()?.forEach { file ->
                if (file.name.startsWith(PENDING_PREFIX) &&
                    file.lastModified() < cutoff
                ) {
                    file.delete()
                }
            }
        } catch (_: Exception) {
            // Pruning is housekeeping only.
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
    fun saveCandidateConfig(
        context: Context,
        configJson: String,
        profileName: String?,
        exitName: String? = null,
        modeLabel: String? = null,
    ) {
        writeAtomically(context, CANDIDATE_FILE, configJson)
        prefs(context).edit()
            .putBoolean(KEY_WAS_CONNECTED, true)
            .putString(KEY_PROFILE_NAME, profileName)
            .commit()
    }

    /**
     * The kernel is running with [configJson]: promote it to
     * last-known-good so boot recovery and start-failure rollback
     * use exactly this config.
     */
    fun promoteToKnownGood(
        context: Context,
        configJson: String,
        profileName: String?,
        exitName: String? = null,
        modeLabel: String? = null,
    ) {
        writeAtomically(context, CONFIG_FILE, configJson)
        prefs(context).edit()
            .putBoolean(KEY_WAS_CONNECTED, true)
            .putString(KEY_PROFILE_NAME, profileName)
            .putString(KEY_GOOD_PROFILE_NAME, profileName)
            .putString(KEY_EXIT_NAME, exitName ?: exitName(context))
            .putString(KEY_MODE_LABEL, modeLabel ?: modeLabel(context))
            .commit()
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
                .commit()
            return null
        }
        prefs.edit()
            .putLong(KEY_RESTART_WINDOW_START, windowStart)
            .putInt(KEY_RESTART_ATTEMPTS, attempts + 1)
            .commit()
        return RESTART_BACKOFF_MS[attempts.coerceAtMost(RESTART_BACKOFF_MS.lastIndex)]
    }

    /** Stable run achieved (or explicit user stop): reset budget. */
    fun resetRestartAttempts(context: Context) {
        prefs(context).edit()
            .putInt(KEY_RESTART_ATTEMPTS, 0)
            .putLong(KEY_RESTART_WINDOW_START, 0L)
            .commit()
    }

    /** Explicit user stop: do not resurrect, reset restart budget. */
    fun markStopped(context: Context) {
        prefs(context).edit()
            .putBoolean(KEY_WAS_CONNECTED, false)
            .putInt(KEY_RESTART_ATTEMPTS, 0)
            .putLong(KEY_RESTART_WINDOW_START, 0L)
            .commit()
    }

    /** Last-known-good config (proven running), never a candidate. */
    fun savedConfig(context: Context): String? = readConfig(context, CONFIG_FILE)

    /**
     * Reserved local-proxy credentials embedded in the
     * last-known-good config (see probe_auth.dart): the copyable
     * `skylane-local` password, the internal-only `probe-*`
     * password, the mixed port, and — when LAN sharing widened
     * that port so only the LAN user is present on it — that
     * LAN username/password. Flutter adopts these when it opens
     * onto a kernel that boot/tile/shortcut resumed from the
     * saved config, so its internal proxy clients authenticate
     * against the running inbounds instead of this process's
     * fresh random credentials. Local/probe passwords are read
     * from any inbound (the loopback SOCKS/HTTP listeners carry
     * them even when the mixed port is LAN-widened); the LAN
     * credential only from the mixed inbound itself. A
     * pre-split saved config has one shared password and no
     * distinct probe value distinct from it — Dart migrates
     * that case. Values never leave the app: read from the
     * app-private config file, handed only to our Dart isolate.
     */
    fun savedLocalProxyCredentials(context: Context): Map<String, Any?>? {
        val config = savedConfig(context) ?: return null
        return try {
            val inbounds = org.json.JSONObject(config)
                .optJSONArray("inbounds") ?: return null
            var localPassword: String? = null
            var probePassword: String? = null
            var mixedPort: Int? = null
            var lanUsername: String? = null
            var lanPassword: String? = null
            for (i in 0 until inbounds.length()) {
                val inbound = inbounds.optJSONObject(i) ?: continue
                val isMixed = inbound.optString("tag") == "mixed-in"
                if (isMixed) {
                    mixedPort = inbound.optInt("listen_port", 0)
                        .takeIf { it > 0 }
                }
                val users = inbound.optJSONArray("users") ?: continue
                for (j in 0 until users.length()) {
                    val user = users.optJSONObject(j) ?: continue
                    val username = user.optString("username")
                    val password = user.optString("password")
                        .takeIf { it.isNotEmpty() } ?: continue
                    when {
                        username == "skylane-local" ->
                            if (localPassword == null) {
                                localPassword = password
                            }
                        username.startsWith("probe-") ->
                            if (probePassword == null) {
                                probePassword = password
                            }
                        isMixed && lanUsername == null -> {
                            lanUsername = username
                            lanPassword = password
                        }
                    }
                }
            }
            mapOf(
                "localPassword" to localPassword,
                "probePassword" to probePassword,
                "mixedPort" to mixedPort,
                "lanUsername" to lanUsername,
                "lanPassword" to lanPassword,
            )
        } catch (e: Exception) {
            null
        }
    }

    /** Legacy single-password readback; see above. */
    fun savedLocalProxyPassword(context: Context): String? =
        savedLocalProxyCredentials(context)
            ?.get("localPassword") as? String

    /** Whether boot recovery should attempt a restart right now. */
    fun shouldAutoConnect(context: Context): Boolean =
        autoConnectOnBoot(context) && wasConnected(context) &&
            savedConfig(context) != null
}
