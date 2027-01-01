/*
 * Adapted from SagerNet/sing-box-for-android `bg/BoxService.kt`
 * (https://github.com/SagerNet/sing-box-for-android, 1.15 line,
 * HEAD 39bf57001c4e5567c160b6eda9c0695c69ea5f00, version
 * 1.15.0-beta.7), Copyright (C) 2022 by nekohasekai.
 * Licensed under GPL-3.0; see the LICENSE file in this repository.
 * SkyLane modifications: profile/database/binder/notification UI
 * replaced by a Host callback interface (config arrives over the
 * existing MethodChannel, state/self-healing stay in the VPN
 * service); root-only features omitted. The bundled kernel stays
 * locked to sing-box v1.15.0-beta.7, so only the libbox API subset
 * present in beta.7 is used.
 */
package com.skylane.app.bg

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.PowerManager
import android.util.Log
import io.nekohasekai.libbox.CommandServer
import io.nekohasekai.libbox.CommandServerHandler
import io.nekohasekai.libbox.OverrideOptions
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.libbox.SetupOptions
import io.nekohasekai.libbox.SystemProxyStatus
import io.nekohasekai.libbox.newCommandServer
import io.nekohasekai.libbox.setup
import java.io.File
import java.util.concurrent.Executors

/**
 * Owns the libbox CommandServer lifecycle (official structure):
 * setup, start/reload, close, Doze idle pause/wake, and the
 * CommandServerHandler callbacks, delegating app-specific state
 * to [Host].
 */
class BoxService(
    private val context: Context,
    private val platformInterface: PlatformInterface,
    private val host: Host,
) : CommandServerHandler {

    interface Host {
        // No default for level here: SkyLaneVpnService implements
        // both this and PlatformInterfaceWrapper, and Kotlin
        // rejects an override whose two supertypes both declare
        // a default for the same parameter. The single default
        // lives in PlatformInterfaceWrapper.stageLog.
        fun stageLog(message: String, level: String)
        fun onServiceStop()
        fun onServiceReload()
        fun systemProxyStatus(): SystemProxyStatus
        fun setSystemProxyEnabled(enabled: Boolean)
        fun onDebugMessage(message: String)
    }

    // Written on the core queue, read by the stop/watchdog
    // interrupt threads and the idle executor: volatile so an
    // interrupt never misses a just-created server.
    @Volatile private var commandServer: CommandServer? = null
    @Volatile private var setupDone = false
    private var idleReceiverRegistered = false

    // Serializes setup + server creation only. The blocking
    // startOrReloadService call and closeService() stay outside
    // it: close must interrupt a hung start, not queue behind it.
    private val setupLock = Any()

    // Doze idle transitions are serialized off the broadcast
    // thread: pause()/wake() block into Go.
    private val idleExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "skylane-idle").apply { isDaemon = true }
    }

    private val idleReceiver = object : BroadcastReceiver() {
        override fun onReceive(receiverContext: Context, intent: Intent) {
            if (intent.action != PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED) return
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
            val idle = receiverContext
                .getSystemService(PowerManager::class.java)?.isDeviceIdleMode == true
            idleExecutor.execute {
                try {
                    if (idle) {
                        host.stageLog("device idle: commandServer.pause()", "info")
                        commandServer?.pause()
                    } else {
                        host.stageLog("device wake: commandServer.wake()", "info")
                        commandServer?.wake()
                    }
                } catch (e: Throwable) {
                    host.stageLog("idle pause/wake failed: ${e.message}", "warn")
                }
            }
        }
    }

    /** Idempotent libbox setup (official setupLibbox equivalent). */
    fun ensureSetup() {
        if (setupDone) return
        synchronized(setupLock) {
            if (setupDone) return
            ensureSetupLocked()
        }
    }

    private fun ensureSetupLocked() {
        val working = File(context.filesDir, "libbox").apply { mkdirs() }
        val temp = File(context.cacheDir, "libbox").apply { mkdirs() }
        setup(
            SetupOptions(
                basePath = context.filesDir.absolutePath,
                workingPath = working.absolutePath,
                tempPath = temp.absolutePath,
                fixAndroidStack = true,
                commandServerListenPort = 0,
                commandServerSecret = "",
                logMaxLines = 3000,
                debug = false,
                crashReportSource = "SkyLane",
                appVersion = "",
                appMarketingVersion = "",
                oomKillerEnabled = false,
                oomKillerDisabled = false,
                oomMemoryLimit = 0L,
                powerReportEnabled = false,
                platformMetadata = "",
            ),
        )
        setupDone = true
    }

    /**
     * Start or hot-reload the core with [configJson]. Blocks until
     * sing-box is up; call off the main thread. The CommandServer
     * is created once and reused across reloads (official pattern).
     */
    fun startOrReload(configJson: String) {
        ensureSetup()
        val server = synchronized(setupLock) {
            commandServer ?: checkNotNull(
                newCommandServer(this, platformInterface),
            ).also {
                it.start()
                commandServer = it
                registerIdleReceiver()
            }
        }
        server.startOrReloadService(
            configJson,
            OverrideOptions(
                autoRedirect = false,
                includePackage = emptyList(),
                excludePackage = emptyList(),
            ),
        )
    }

    /** Interrupt/stop the running core service, keep the server. */
    fun closeService() {
        try {
            commandServer?.closeService()
        } catch (e: Throwable) {
            Log.w(TAG, "closeService failed", e)
        }
    }

    /** Full teardown: close service + server, drop idle receiver. */
    fun shutdown() {
        closeService()
        unregisterIdleReceiver()
        // No goClose call: not verified in the beta.7 binding;
        // dropping the reference matches prior SkyLane behaviour.
        commandServer = null
    }

    private fun registerIdleReceiver() {
        if (idleReceiverRegistered) return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        try {
            val filter = IntentFilter(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.registerReceiver(idleReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("UnspecifiedRegisterReceiverFlag")
                context.registerReceiver(idleReceiver, filter)
            }
            idleReceiverRegistered = true
        } catch (e: Throwable) {
            host.stageLog("idle receiver register failed: ${e.message}", "warn")
        }
    }

    private fun unregisterIdleReceiver() {
        if (!idleReceiverRegistered) return
        idleReceiverRegistered = false
        try { context.unregisterReceiver(idleReceiver) } catch (_: Throwable) {}
    }

    // ---- CommandServerHandler (libbox callbacks) ----

    override fun serviceStop() = host.onServiceStop()

    override fun serviceReload() = host.onServiceReload()

    override fun getSystemProxyStatus(): SystemProxyStatus = host.systemProxyStatus()

    override fun setSystemProxyEnabled(enabled: Boolean) =
        host.setSystemProxyEnabled(enabled)

    override fun triggerNativeCrash() {
        // Official delays so the caller can flush state first.
        Thread {
            Thread.sleep(200)
            throw RuntimeException("debug native crash")
        }.start()
    }

    override fun writeDebugMessage(message: String) = host.onDebugMessage(message)

    override fun connectSSHAgent(): Int = -1

    companion object {
        private const val TAG = "BoxService"
    }
}
