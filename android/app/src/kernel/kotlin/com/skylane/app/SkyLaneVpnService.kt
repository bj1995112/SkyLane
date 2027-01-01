package com.skylane.app

import com.skylane.app.bg.BoxService
import com.skylane.app.bg.DefaultNetworkMonitor
import com.skylane.app.bg.LocalResolver
import com.skylane.app.bg.PlatformInterfaceWrapper

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.IpPrefix
import android.net.NetworkCapabilities
import android.net.ProxyInfo
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.util.Log
import io.nekohasekai.libbox.CommandClient
import io.nekohasekai.libbox.CommandClientHandler
import io.nekohasekai.libbox.CommandClientOptions
import io.nekohasekai.libbox.CommandConnections
import io.nekohasekai.libbox.CommandGroup
import io.nekohasekai.libbox.CommandLog
import io.nekohasekai.libbox.CommandServer
import io.nekohasekai.libbox.CommandStatus
import io.nekohasekai.libbox.ConnectionEvents
import io.nekohasekai.libbox.Connections
import io.nekohasekai.libbox.DNSModeDisabled
import io.nekohasekai.libbox.LocalDNSTransport
import io.nekohasekai.libbox.LogEntry
import io.nekohasekai.libbox.OutboundGroup
import io.nekohasekai.libbox.OutboundGroupItem
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.libbox.StatusMessage
import io.nekohasekai.libbox.SystemProxyStatus
import io.nekohasekai.libbox.TunOptions
import io.nekohasekai.libbox.newCommandClient
import io.nekohasekai.libbox.newConnections
import io.nekohasekai.libbox.setup
import java.io.File
import java.net.InetAddress
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import io.nekohasekai.libbox.Notification as LibboxNotification
import org.json.JSONObject
import kotlin.coroutines.resume

/**
 * SkyLane 的 VPN 前台服务（官方 bg/VPNService 对应物）：TUN 建立、
 * socket protect、状态机与崩溃自愈、Flutter 事件转发。服务层结构
 * 按官方 sing-box-for-android bg/ 五件套移植（BoxService /
 * PlatformInterfaceWrapper / DefaultNetworkMonitor / LocalResolver，
 * GPL-3.0，来源与改动见各文件头），MethodChannel 不变。
 *
 * libbox API 已按 sing-box v1.15.0-beta.7 的 sing-ffi 生成绑定逐项核对
 * （PlatformInterface 29 方法、切片/List 代替迭代器、顶层函数代替
 * Libbox 类、LocalDNSTransport 为 suspend 函数）；升级内核版本时须
 * 重新核对，见 docs/kernel-integration.md。
 */
class SkyLaneVpnService : VpnService(), PlatformInterfaceWrapper, BoxService.Host {

    companion object {
        private const val TAG = "SkyLaneVpnService"
        const val ACTION_START = "com.skylane.app.action.START"
        const val ACTION_STOP = "com.skylane.app.action.STOP"
        const val ACTION_UPDATE_LABELS =
            "com.skylane.app.action.UPDATE_LABELS"
        const val EXTRA_CONFIG_TOKEN = "configToken"
        const val EXTRA_PROFILE_NAME = "profileName"
        const val EXTRA_EXIT_NAME = "exitName"
        const val EXTRA_MODE_LABEL = "modeLabel"
        private const val NOTIFICATION_ID = 1001
        // Stage-log rotation cap (~256 KB, one rotated copy kept).
        private const val STAGE_LOG_MAX_BYTES = 256L * 1024L
        private val DOMAIN_PATTERN =
            Regex("""\b(?:[a-zA-Z0-9-]+\.)+[a-zA-Z]{2,}\b""")
        // Suffixes that look domain-shaped but are file names /
        // code identifiers in our own stage lines.
        private val NON_DOMAIN_SUFFIXES =
            setOf("log", "json", "txt", "kt", "tmp", "aar", "apk")
        private const val CHANNEL_ID = "skylane_vpn"
        private const val CORE_CHANNEL_ID = "skylane_core"
        // ---- Lifecycle serialization (shared across instances) ----
        // A stop/start cycle can recreate the service while the old
        // core thread is still hung in startOrReloadService, so the
        // queue and its bookkeeping live in the companion: every
        // start/stop cleanup runs on this one thread, in request
        // order, never concurrently. The only work allowed off the
        // queue is the closeService() interrupt, which must reach
        // Go even while a start is hung (the queued stop cleanup
        // then runs after the start unwinds).
        private val coreExecutor =
            Executors.newSingleThreadExecutor { runnable ->
                Thread(runnable, "skylane-core").apply { isDaemon = true }
            }

        // Guards startInFlight / pending* / stopQueued / stopTicket.
        // Claim-and-queue decisions happen under this lock
        // synchronously in startWithConfig/requestStop, so a config
        // queued while a start finishes can neither be lost (the
        // old check-then-queue race) nor start twice.
        private val lifecycleLock = Any()
        @Volatile private var startInFlight = false
        private val startGeneration = AtomicInteger(0)

        // Latest config requested while a start/reload was already
        // in flight (e.g. switching scenes twice quickly). The old
        // behaviour dropped it, so the kernel kept the previous
        // scene while the UI showed the new one. Applied as soon
        // as the in-flight start returns. Guarded by lifecycleLock.
        private var pendingConfig: String? = null
        private var pendingProfileName: String? = null
        private var pendingExitName: String? = null
        private var pendingModeLabel: String? = null
        private var pendingIsReload: Boolean = false

        // Queued stop cleanup, deduplicated; a fresh start bumps
        // stopTicket so the queued stop becomes a no-op instead of
        // killing the new session. Guarded by lifecycleLock.
        private var stopQueued = false
        private var stopTicket = 0

        // Explicit user/system stop suppresses crash self-healing;
        // cleared on every fresh start request.
        private val userStopRequested = AtomicBoolean(false)
    }

    // Delayed auto-restart / stable-run budget reset. Daemon so a
    // pending restart never keeps the process alive on its own;
    // the foreground service + START_STICKY do that.
    private val healExecutor = Executors.newSingleThreadScheduledExecutor { runnable ->
        Thread(runnable, "skylane-heal").apply { isDaemon = true }
    }
    @Volatile private var lastRunningConfig: String? = null

    // Kernel start/stop run on the companion coreExecutor, never
    // on the main thread: startOrReloadService blocks until
    // sing-box is up (TUN setup, interface monitor, DNS), and the
    // default-network callback is delivered on the main looper —
    // blocking main while the core waits for interface updates
    // can deadlock into a permanent "启动中".

    // Official bg/ structure: BoxService owns the CommandServer,
    // DefaultNetworkMonitor the underlying network, LocalResolver
    // platform DNS, PlatformInterfaceWrapper the remaining
    // PlatformInterface defaults. This class keeps TUN building,
    // state/self-healing and the Flutter event forwarding.
    override val platformContext: Context get() = this
    override val networkMonitor: DefaultNetworkMonitor by lazy {
        DefaultNetworkMonitor(this, ::stageLog) { networks ->
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                setUnderlyingNetworks(networks)
            }
        }
    }
    override val localResolver: LocalResolver by lazy {
        LocalResolver(
            networkProvider = {
                networkMonitor.defaultNetwork
                    ?: networkMonitor.captureDefaultNetwork()
            },
            log = ::stageLog,
        )
    }
    private val boxService: BoxService by lazy {
        BoxService(this, this, this)
    }
    @Volatile private var systemProxyAvailable = false
    @Volatile private var systemProxyEnabled = true
    @Volatile private var logClient: CommandClient? = null
    // Wanted = a running session should hold a subscription.
    // It stays false while starting/reloading: subscribing
    // before startOrReloadService returns kills the
    // status/connections/groups streams (the daemon instance
    // is not STARTED yet), which left insights at zero after
    // every reconnect. The full subscription is only created
    // after the state flips to running.
    @Volatile private var logClientWanted = false
    // Ready means the first writeStatus frame of the current
    // generation arrived. setDefaultLogLevel alone must not
    // set it: the log stream can live while the other streams
    // are dead, and urlTest/selectOutbound gate on this flag.
    @Volatile private var logClientReady = false
    // Session generation: bumped before every start/reload and
    // on disconnect. Handlers capture it; late callbacks from
    // an older session are ignored.
    private val logClientGeneration = AtomicInteger(0)
    // Client-instance id within a session: a retry replaces the
    // client under the same generation, and the replaced
    // client's late disconnected callback must not tear down
    // its healthy successor.
    private val logClientInstanceId = AtomicInteger(0)
    // Guards generation/instance transitions, ready + first-
    // frame flags, attempt counter and the pending retry.
    // Never held while acquiring connectionStoreLock.
    private val logClientLock = Any()
    private var logClientAttempt = 0
    private var logClientRetryFuture: ScheduledFuture<*>? = null
    private var firstStatusSeen = false
    private var firstGroupsSeen = false
    private var firstConnectionsSeen = false
    @Volatile private var tunFd: ParcelFileDescriptor? = null

    @Volatile
    var state: String = "stopped"
        private set

    @Volatile
    var profileName: String? = null
        private set

    /** 出口 / 模式 labels for the notification and QS tile. */
    @Volatile
    var exitName: String? = null
        private set

    @Volatile
    var modeLabel: String? = null
        private set

    @Volatile
    var startedAtEpochMs: Long = 0L
        private set

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                profileName = intent.getStringExtra(EXTRA_PROFILE_NAME)
                exitName = intent.getStringExtra(EXTRA_EXIT_NAME)
                    ?: BootState.exitName(this)
                modeLabel = intent.getStringExtra(EXTRA_MODE_LABEL)
                    ?: BootState.modeLabel(this)
                // Config arrives via file, never the Intent (Binder
                // size limit): a token names the pending file
                // KernelChannel wrote; no token is BootReceiver,
                // resuming the last-known-good config file. A token
                // whose file is gone is an error, never a silent
                // fallback to a stale config.
                val token = intent.getStringExtra(EXTRA_CONFIG_TOKEN)
                val config = if (token != null) {
                    BootState.consumePendingStartConfig(this, token)
                } else {
                    BootState.savedConfig(this)
                }
                if (config.isNullOrBlank()) {
                    setState("error", "missing config")
                    stopSelf()
                } else {
                    userStopRequested.set(false)
                    startWithConfig(config)
                }
            }
            null -> {
                // Android Always-on VPN (or a sticky restart) starts
                // the service with no intent: resume the last saved
                // config instead of dying with "missing config".
                val saved = BootState.savedConfig(this)
                if (saved != null && BootState.wasConnected(this)) {
                    userStopRequested.set(false)
                    profileName = BootState.knownGoodProfileName(this)
                    exitName = BootState.exitName(this)
                    modeLabel = BootState.modeLabel(this)
                    stageLog("always-on restart: resuming saved config")
                    startWithConfig(saved)
                } else {
                    stageLog("null intent with no saved config; stopping", "warn")
                    stopSelf()
                }
            }
            ACTION_UPDATE_LABELS -> {
                // Exit re-picked while running (auto urltest /
                // manual live switch): rename the notification
                // and QS labels in place, no config reload.
                profileName =
                    intent.getStringExtra(EXTRA_PROFILE_NAME) ?: profileName
                exitName = intent.getStringExtra(EXTRA_EXIT_NAME) ?: exitName
                modeLabel =
                    intent.getStringExtra(EXTRA_MODE_LABEL) ?: modeLabel
                KernelState.profileName = profileName
                KernelState.exitName = exitName
                KernelState.modeLabel = modeLabel
                BootState.updateLabels(this, profileName, exitName, modeLabel)
                lastNotificationMs = 0L
                updateNotification()
            }
            ACTION_STOP -> requestStop(suppressHeal = true)
        }
        return START_STICKY
    }

    /**
     * Queue a start/reload. The claim-or-queue decision is made
     * synchronously under [lifecycleLock]: exactly one startCore
     * is ever in flight, later configs coalesce into the pending
     * slot (newest wins) and are applied when it returns.
     */
    private fun startWithConfig(
        config: String,
        isRollback: Boolean = false,
        forceReload: Boolean = false,
    ) {
        if (userStopRequested.get()) {
            // Internal callers (core reload callback, system-proxy
            // toggle, heal timer) must not resurrect a tunnel the
            // user just stopped; fresh starts clear the flag first.
            stageLog("start ignored: user stop requested")
            return
        }
        // A start while already running is a hot reload: its
        // success/failure must emit the 配置已应用 / 配置已回滚
        // marker the Dart engine's reload receipt waits for. A
        // config queued behind a reload keeps that classification
        // even though state has since moved to starting/error.
        val isReload = forceReload || state == "running"
        var generation = -1
        synchronized(lifecycleLock) {
            // A fresh start invalidates any queued stop cleanup.
            stopTicket++
            stopQueued = false
            if (startInFlight) {
                pendingConfig = config
                pendingProfileName = profileName
                pendingExitName = exitName
                pendingModeLabel = modeLabel
                pendingIsReload = isReload || lastRunningConfig != null
            } else {
                startInFlight = true
                generation = startGeneration.incrementAndGet()
            }
        }
        if (generation < 0) {
            stageLog("start queued: start already in progress")
            return
        }
        setState("starting")
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(
                NOTIFICATION_ID,
                buildNotification(),
                android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else {
            startForeground(NOTIFICATION_ID, buildNotification())
        }
        coreExecutor.execute {
            startCore(config, isRollback, isReload, generation)
        }
    }

    /**
     * Queue a stop. Cleanup (TUN close, state, stopSelf) runs on
     * the serial core queue after any in-flight start unwinds;
     * the closeService() interrupt is fired immediately off-queue
     * so a hung startOrReloadService is interrupted instead of
     * the stop waiting behind it. Duplicate stops coalesce, and
     * a start requested after this stop invalidates the queued
     * cleanup via the stop ticket.
     */
    private fun requestStop(suppressHeal: Boolean) {
        if (suppressHeal) {
            userStopRequested.set(true)
            // Invalidate the in-flight start: its late success must
            // not promote a config or report running after the user
            // stopped.
            startGeneration.incrementAndGet()
        }
        val ticket: Int
        synchronized(lifecycleLock) {
            if (suppressHeal) {
                pendingConfig = null
                pendingProfileName = null
                pendingExitName = null
                pendingModeLabel = null
                pendingIsReload = false
            }
            if (stopQueued) return
            stopQueued = true
            ticket = ++stopTicket
        }
        if (state == "stopped" && !startInFlight) {
            synchronized(lifecycleLock) { stopQueued = false }
            stopSelf()
            return
        }
        Thread({
            try { boxService.closeService() } catch (_: Throwable) {}
        }, "skylane-stop-interrupt").start()
        coreExecutor.execute {
            val current = synchronized(lifecycleLock) {
                if (ticket == stopTicket) {
                    stopQueued = false
                    true
                } else {
                    false
                }
            }
            if (current) stopCore()
        }
    }

    override fun onRevoke() {
        // User revoked VPN permission / another VPN took over:
        // never self-heal against that.
        BootState.markStopped(this)
        requestStop(suppressHeal = true)
        super.onRevoke()
    }

    override fun onDestroy() {
        requestStop(suppressHeal = false)
        super.onDestroy()
    }

    // Guards stage-log appends/rotation across the core, heal and
    // network-callback threads.
    private val stageLogLock = Any()

    override fun stageLog(message: String, level: String) {
        // Exception text embedded in stage lines can carry node
        // server domains (dial errors etc.); stage logs are
        // lifecycle diagnostics that get persisted and shared for
        // debugging, so strip hostnames before they reach logcat,
        // the UI log or disk. IPs and plain file names (core.log)
        // are kept.
        val safe = stripDomains(message)
        val effectiveLevel =
            if (level in setOf("debug", "info", "warn", "error")) {
                level
            } else {
                "info"
            }
        when (effectiveLevel) {
            "debug" -> Log.d(TAG, safe)
            "warn" -> Log.w(TAG, safe)
            "error" -> Log.e(TAG, safe)
            else -> Log.i(TAG, safe)
        }
        KernelEvents.emitLog(effectiveLevel, "[stage] $safe")
        try {
            synchronized(stageLogLock) {
                val file = File(filesDir, "kernel-stage.log")
                // Rotate instead of growing without bound: this
                // file was appended on every stage line forever.
                if (file.length() > STAGE_LOG_MAX_BYTES) {
                    val rotated = File(filesDir, "kernel-stage.log.1")
                    try {
                        if (rotated.exists()) rotated.delete()
                        file.renameTo(rotated)
                    } catch (_: Exception) {
                        try {
                            file.writeText("")
                        } catch (_: Exception) {
                        }
                    }
                }
                file.appendText(
                    "${System.currentTimeMillis()} $effectiveLevel $safe\n",
                )
            }
        } catch (_: Exception) {
        }
    }

    private fun stripDomains(message: String): String =
        DOMAIN_PATTERN.replace(message) { match ->
            val host = match.value
            val tld = host.substringAfterLast('.').lowercase()
            if (tld in NON_DOMAIN_SUFFIXES) host else "<domain>"
        }

    /**
     * Runs on [coreExecutor]; may block while sing-box starts.
     * [generation] was claimed in startWithConfig; an explicit
     * stop bumps the counter, so a late return after a stop is
     * recognised as interrupted instead of reporting running.
     */
    private fun startCore(
        configJson: String,
        isRollback: Boolean = false,
        isReload: Boolean = false,
        generation: Int,
    ) {
        val watchdogTimedOut = AtomicBoolean(false)
        // Watchdog: if startOrReloadService never returns, surface
        // an error and interrupt the Go start via closeService()
        // instead of hanging in 启动中 forever. The futures are
        // cancelled in the finally below: shutdown() alone does
        // not cancel already-scheduled tasks, so a healthy start
        // used to get a bogus timeout line (and a core.log tail
        // dump) 25 s after it was already running.
        val watchdog = Executors.newSingleThreadScheduledExecutor { runnable ->
            Thread(runnable, "skylane-watchdog").apply { isDaemon = true }
        }
        val timeoutFuture = watchdog.schedule({
            // Only a genuine timeout of this very start logs or
            // interrupts: already running, superseded by a newer
            // start, or stopped by the user all stay silent.
            if (startInFlight &&
                generation == startGeneration.get() &&
                state != "running"
            ) {
                stageLog(
                    "内核启动超过 25 秒还没好，正在中断这次启动 " +
                        "gen=$generation state=$state",
                    "warn",
                )
                emitCoreLogTail("watchdog", "warn")
                watchdogTimedOut.set(true)
                Thread({
                    try { boxService.closeService() } catch (_: Throwable) {}
                }, "skylane-watchdog-stop").start()
            }
        }, 25, TimeUnit.SECONDS)
        val diagnosticFuture = watchdog.schedule({
            if (generation == startGeneration.get() && state == "starting") {
                emitCoreLogTail("starting-8s", "info")
            }
        }, 8, TimeUnit.SECONDS)
        var failure: Throwable? = null
        try {
            stageLog("startCore begin thread=${Thread.currentThread().name} configBytes=${configJson.length} rollback=$isRollback")
            networkMonitor.captureDefaultNetwork()
            // Official client starts its default-network monitor
            // BEFORE startOrReloadService, independent of the core
            // listener, so a default network is already known (and
            // LocalResolver can use it) when the core asks.
            networkMonitor.start()
            // Tear the previous session's subscription down and
            // reset ready/first-frame state BEFORE the reload,
            // but do not subscribe yet: the new subscription is
            // created after startOrReloadService returns and
            // the state is running (see connectLogClient call
            // below), otherwise the daemon kills the streams.
            prepareLogClientSession()
            stageLog("commandServer ready, startOrReloadService")
            boxService.startOrReload(withCoreLogOutput(configJson))
            if (watchdogTimedOut.get()) {
                // closeService() interrupted a hung start; a late
                // return is not a running kernel.
                throw IllegalStateException("内核启动超时（25s），已中断")
            }
            if (generation != startGeneration.get() ||
                userStopRequested.get()
            ) {
                // User stopped while this start was in flight (the
                // stop interrupt may have let it return normally):
                // do not promote or report running; the queued
                // stop cleanup owns the final state.
                throw IllegalStateException("启动已被停止请求中断")
            }
            startedAtEpochMs = System.currentTimeMillis()
            lastRunningConfig = configJson
            // Proven running: promote to last-known-good for boot
            // recovery and future start-failure rollback.
            BootState.promoteToKnownGood(
                this, configJson, profileName, exitName, modeLabel,
            )
            stageLog("startOrReloadService returned")
            setState(
                "running",
                if (isRollback) "新配置启动失败，已回滚到上次可用配置" else "内核已启动",
            )
            // Reload receipt markers for the Dart engine (log
            // channel; _resolveReloadMarker). Rollback success is
            // the rolled-back receipt even when the failing config
            // was a reload; plain reload success is applied.
            when {
                isRollback ->
                    KernelEvents.emitLog("error", "[reload] 配置已回滚到上次可用配置")
                isReload ->
                    KernelEvents.emitLog("info", "[reload] 配置已应用")
            }
            // Daemon is STARTED now: create the full
            // status/connections/groups/log subscription. A
            // 5 s no-first-frame watchdog inside connectLogClient
            // retries with backoff if the streams stay silent.
            connectLogClient()
            // Stable for 60s: crash-restart budget resets, so an
            // isolated crash hours later still self-heals.
            healExecutor.schedule({
                if (generation == startGeneration.get() && state == "running") {
                    BootState.resetRestartAttempts(this)
                    stageLog("stable run 60s: restart budget reset")
                }
            }, 60, TimeUnit.SECONDS)
        } catch (e: Throwable) {
            // Throwable, not just Exception: a linkage/native Error
            // must still reach the UI instead of leaving it in
            // "启动中" with no message.
            failure = e
            // Warn, not error: the state error / rollback marker
            // already counts this failure once in the UI.
            stageLog(
                "startCore failed: ${e.javaClass.simpleName}: ${e.message}",
                "warn",
            )
            emitCoreLogTail("start-failed", "warn")
            Log.e(TAG, "start core failed", e)
        } finally {
            timeoutFuture.cancel(false)
            diagnosticFuture.cancel(false)
            watchdog.shutdown()
        }
        // Release the claim and take the queued config atomically:
        // a start requested from here on either lands in the
        // pending slot before this take (and is applied below) or
        // claims the next start itself — never lost in between.
        val queued: String?
        val queuedName: String?
        val queuedExit: String?
        val queuedMode: String?
        val queuedIsReload: Boolean
        synchronized(lifecycleLock) {
            startInFlight = false
            queued = pendingConfig
            queuedName = pendingProfileName
            queuedExit = pendingExitName
            queuedMode = pendingModeLabel
            queuedIsReload = pendingIsReload
            pendingConfig = null
            pendingProfileName = null
            pendingExitName = null
            pendingModeLabel = null
            pendingIsReload = false
        }
        when {
            userStopRequested.get() -> {
                // The queued stop cleanup owns the final state;
                // reporting error here would flash a failure for a
                // deliberate stop.
                stageLog("start unwound after user stop")
            }
            queued != null -> {
                // A scene switch queued during this start is the
                // newest intent; it wins over rollback.
                profileName = queuedName
                exitName = queuedExit
                modeLabel = queuedMode
                stageLog("applying queued config")
                startWithConfig(queued, forceReload = queuedIsReload)
            }
            failure != null ->
                handleStartFailure(configJson, isRollback, failure!!, isReload)
        }
    }

    /**
     * Start failure self-healing, in order:
     * 1. Roll back to the last-known-good config (once) when the
     *    failing config is not already it.
     * 2. Otherwise auto-restart the same config with backoff,
     *    bounded by the persisted restart budget.
     * 3. Budget exhausted: surface the error and stop for real.
     */
    private fun handleStartFailure(
        configJson: String,
        isRollback: Boolean,
        failure: Throwable,
        isReload: Boolean = false,
    ) {
        val good = BootState.savedConfig(this)
        if (!isRollback && good != null && good != configJson) {
            stageLog("start failed; rolling back to last-known-good config", "warn")
            profileName = BootState.knownGoodProfileName(this)
            setState("starting", "新配置启动失败，正在回滚到上次可用配置…")
            startWithConfig(good, isRollback = true)
            return
        }
        scheduleAutoRestart(
            configJson,
            "内核启动失败（${failure.message ?: failure.javaClass.simpleName}）",
            isReload,
        )
    }

    /**
     * Bounded auto-restart with backoff (2s/5s/15s, max 3 per
     * 10 min, persisted across process death). Used for start
     * failures with no rollback target and for the core stopping
     * unexpectedly while running. Exhaustion surfaces [reason]
     * as the final error instead of looping forever.
     */
    private fun scheduleAutoRestart(
        configJson: String,
        reason: String,
        isReload: Boolean = false,
    ) {
        if (userStopRequested.get()) return
        val delayMs = BootState.consumeRestartAttempt(this)
        if (delayMs == null) {
            stageLog("auto-restart budget exhausted; giving up: $reason", "warn")
            setState("error", "$reason；自动重启次数已用完，请手动重连")
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return
        }
        stageLog("auto-restart in ${delayMs}ms: $reason")
        setState("starting", "$reason，${delayMs / 1000} 秒后自动重启…")
        healExecutor.schedule({
            if (userStopRequested.get() || state == "running") return@schedule
            // Clean half-dead core/TUN state before restarting, on
            // the serial core queue so it cannot race a start/stop
            // cleanup. Skipped while a start is in flight: that
            // start (or the queued config behind it) owns the core.
            if (!startInFlight) {
                coreExecutor.execute {
                    try { boxService.closeService() } catch (_: Throwable) {}
                    try { tunFd?.close() } catch (_: Exception) {}
                    tunFd = null
                }
            }
            startWithConfig(configJson, forceReload = isReload)
        }, delayMs, TimeUnit.MILLISECONDS)
    }

    private fun stopCore() {
        if (state == "stopped") return
        setState("stopping")
        try {
            boxService.closeService()
        } catch (e: Throwable) {
            Log.w(TAG, "closeService failed", e)
        }
        try {
            tunFd?.close()
        } catch (_: Exception) {
        }
        tunFd = null
        networkMonitor.stop()
        disconnectLogClient()
        startedAtEpochMs = 0L
        setState("stopped")
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun setState(newState: String, message: String? = null) {
        state = newState
        KernelState.state = newState
        KernelState.profileName = profileName
        KernelState.exitName = exitName
        KernelState.modeLabel = modeLabel
        KernelState.startedAtEpochMs = startedAtEpochMs
        KernelEvents.emitState(newState, message)
        if (newState == "running" || newState == "starting") {
            // Flip 连接中/已连接 + chronometer immediately,
            // bypassing the rate-update throttle.
            lastNotificationMs = 0L
            updateNotification()
        }
    }

    /** Last notification refresh (rate updates are throttled
     *  to ~5 s so the shade does not churn every status tick). */
    @Volatile private var lastNotificationMs: Long = 0L

    private fun formatRate(bytesPerSec: Long): String {
        val bps = bytesPerSec.coerceAtLeast(0L)
        return when {
            bps < 1024L -> "$bps B/s"
            bps < 1024L * 1024L -> "%.1f KB/s".format(bps / 1024.0)
            else -> "%.2f MB/s".format(bps / (1024.0 * 1024.0))
        }
    }

    private fun formatBytes(bytes: Long): String {
        val b = bytes.coerceAtLeast(0L)
        return when {
            b < 1024L -> "$b B"
            b < 1024L * 1024L -> "%.1f KB".format(b / 1024.0)
            b < 1024L * 1024L * 1024L -> "%.1f MB".format(b / (1024.0 * 1024.0))
            else -> "%.2f GB".format(b / (1024.0 * 1024.0 * 1024.0))
        }
    }

    /**
     * Foreground notification: 出口 · 模式 at a glance, expanded
     * BigText with 出口/模式/速率/累计， a chronometer for 连接时长
     * (setWhen + usesChronometer, so the system ticks it without
     * us reposting), and 断开 / 打开 actions. Rate lines refresh
     * from writeStatus at most every ~5 s via [updateNotification].
     */
    private fun buildNotification(): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    "SkyLane VPN",
                    NotificationManager.IMPORTANCE_LOW,
                ),
            )
        }
        val openIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val stopIntent = PendingIntent.getService(
            this,
            1,
            Intent(this, SkyLaneVpnService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val running = state == "running"
        val exit = exitName ?: profileName ?: "自动选择"
        val mode = modeLabel ?: profileName ?: "规则"
        val summary = "出口 $exit · $mode"
        val detail = buildString {
            append("出口：").append(exit).append("\n")
            append("模式：").append(mode).append("\n")
            append("速率：↓ ").append(formatRate(KernelState.downlinkBps))
            append("  ↑ ").append(formatRate(KernelState.uplinkBps)).append("\n")
            append("累计：↓ ").append(formatBytes(KernelState.downlinkBytes))
            append("  ↑ ").append(formatBytes(KernelState.uplinkBytes))
        }
        builder
            .setContentTitle(if (running) "SkyLane 已连接" else "SkyLane 连接中…")
            .setContentText(summary)
            .setStyle(Notification.BigTextStyle().bigText(detail))
            .setSmallIcon(R.drawable.ic_qs_tile)
            .setContentIntent(openIntent)
            .addAction(
                android.R.drawable.ic_media_pause,
                "断开",
                stopIntent,
            )
            .addAction(
                android.R.drawable.ic_menu_view,
                "打开",
                openIntent,
            )
            .setOngoing(true)
            .setOnlyAlertOnce(true)
        if (running && startedAtEpochMs > 0L) {
            // 连接时长：系统 chronometer 自行走字，无需定时重发通知。
            builder.setWhen(startedAtEpochMs)
                .setUsesChronometer(true)
                .setShowWhen(true)
        }
        return builder.build()
    }

    /** Repost the foreground notification with fresh rates. */
    private fun updateNotification() {
        if (state != "running" && state != "starting") return
        val now = System.currentTimeMillis()
        if (now - lastNotificationMs < 5_000L) return
        lastNotificationMs = now
        try {
            getSystemService(NotificationManager::class.java)
                .notify(NOTIFICATION_ID, buildNotification())
        } catch (_: Exception) {
            // Notification permission off; tunnel unaffected.
        }
    }

    // ---- PlatformInterface（libbox 回调） ----

    override fun autoDetectInterfaceControl(fd: Int) {
        // 出站 socket 绕过 TUN，防止回环。
        // Official client ignores the result; throwing here turns
        // a transient protect failure into a fatal dial error.
        if (!protect(fd)) {
            stageLog("autoDetectInterfaceControl protect($fd) returned false", "warn")
        }
    }

    /** Whether the underlying (non-VPN) network is metered. */
    private fun underlyingMetered(): Boolean {
        return try {
            val connectivity =
                getSystemService(ConnectivityManager::class.java)
                    ?: return true
            val network = networkMonitor.defaultNetwork
                ?: networkMonitor.captureDefaultNetwork()
                ?: return true
            val caps = connectivity.getNetworkCapabilities(network)
                ?: return true
            !caps.hasCapability(
                NetworkCapabilities.NET_CAPABILITY_NOT_METERED,
            )
        } catch (_: Exception) {
            true
        }
    }

    override fun openTun(options: TunOptions): Int {
        stageLog(
            "openTun mtu=${options.mtu} autoRoute=${options.autoRoute}",
        )
        if (prepare(this) != null) error("android: missing vpn permission")
        val builder = Builder()
            .setSession(profileName ?: "SkyLane")
            .setMtu(options.mtu)
            // No setBlocking(false): official client leaves the
            // default blocking fd; sing-tun/gVisor reads assume it.

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            // Mirror the underlying network instead of always
            // claiming unmetered: on mobile data the hardcoded
            // false told the system (and every app) this VPN was
            // free, so background sync / large downloads ran as
            // if on Wi-Fi. Unknown underlying network counts as
            // metered (conservative for the user's data plan).
            builder.setMetered(underlyingMetered())
        }

        for (prefix in options.inet4Address) {
            builder.addAddress(prefix.address, prefix.prefix)
        }
        for (prefix in options.inet6Address) {
            builder.addAddress(prefix.address, prefix.prefix)
        }

        if (options.autoRoute) {
            if (options.dnsMode != DNSModeDisabled) {
                for (dnsServer in options.dnsServerAddress) {
                    builder.addDnsServer(dnsServer)
                }
            }
            // RouteRange 是内核预计算的路由范围，各 API 级别都可直接 addRoute，
            // 无需 API 33 的 excludeRoute。
            var hasRoute = false
            for (prefix in options.inet4RouteRange) {
                builder.addRoute(prefix.address, prefix.prefix)
                hasRoute = true
            }
            for (prefix in options.inet6RouteRange) {
                builder.addRoute(prefix.address, prefix.prefix)
                hasRoute = true
            }
            if (!hasRoute) {
                builder.addRoute("0.0.0.0", 0)
                builder.addRoute("::", 0)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                for (prefix in options.inet4RouteExcludeAddress) {
                    try {
                        builder.excludeRoute(
                            IpPrefix(
                                java.net.InetAddress.getByName(prefix.address),
                                prefix.prefix,
                            ),
                        )
                    } catch (e: Exception) {
                        stageLog("excludeRoute4 failed: ${e.message}", "warn")
                    }
                }
                for (prefix in options.inet6RouteExcludeAddress) {
                    try {
                        builder.excludeRoute(
                            IpPrefix(
                                java.net.InetAddress.getByName(prefix.address),
                                prefix.prefix,
                            ),
                        )
                    } catch (e: Exception) {
                        stageLog("excludeRoute6 failed: ${e.message}", "warn")
                    }
                }
            }
            // Per-app proxy (compiler include_package/exclude_package).
            // Android forbids mixing allowed+disallowed lists, and
            // our own package must never enter the TUN: in include
            // mode it is simply left out of the allowed list; only
            // in exclude/off mode do we addDisallowedApplication(self).
            val includePackages = options.includePackage
                .filter { it != packageName }
            var allowedCount = 0
            for (pkg in includePackages) {
                try {
                    builder.addAllowedApplication(pkg)
                    allowedCount++
                } catch (e: Exception) {
                    Log.w(TAG, "addAllowedApplication($pkg) failed", e)
                }
            }
            // Fail closed: include mode was requested (raw list
            // non-empty) but filtering (only self selected) or
            // addAllowedApplication failures (uninstalled apps,
            // the compiler's empty-include sentinel) left nothing
            // allowed. Establishing now would proxy every app —
            // the opposite of include mode — so refuse to start.
            if (options.includePackage.isNotEmpty() && allowedCount == 0) {
                error(
                    "per-app include mode has no usable application " +
                        "(selected apps are uninstalled or empty); " +
                        "refusing to start instead of proxying all apps",
                )
            }
            if (includePackages.isEmpty()) {
                for (pkg in options.excludePackage) {
                    if (pkg == packageName) continue
                    try {
                        builder.addDisallowedApplication(pkg)
                    } catch (e: Exception) {
                        Log.w(TAG, "addDisallowedApplication($pkg) failed", e)
                    }
                }
                // 自身流量永不进 TUN（protect 之外的第二道防回环）。
                try {
                    builder.addDisallowedApplication(packageName)
                } catch (_: Exception) {
                }
            }
            if (includePackages.isNotEmpty() ||
                options.excludePackage.isNotEmpty()
            ) {
                stageLog(
                    "per-app include=${includePackages.size} " +
                        "exclude=${options.excludePackage.size}",
                )
            }
        }

        if (options.httpProxyEnabled && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            systemProxyAvailable = true
            if (systemProxyEnabled) {
                builder.setHttpProxy(
                    ProxyInfo.buildDirectProxy(
                        options.httpProxyServer,
                        options.httpProxyServerPort,
                        options.httpProxyBypassDomain,
                    ),
                )
            }
        } else {
            systemProxyAvailable = false
        }

        val fd = builder.establish()
            ?: throw IllegalStateException("VpnService.Builder.establish() returned null")
        stageLog("openTun establish ok fd=${fd.fd}")
        tunFd?.close()
        tunFd = fd
        return fd.fd
    }

    override fun sendNotification(notification: LibboxNotification) {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(
                    CORE_CHANNEL_ID,
                    "SkyLane",
                    NotificationManager.IMPORTANCE_DEFAULT,
                ),
            )
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CORE_CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val built = builder
            .setContentTitle(notification.title)
            .setContentText(notification.body)
            .setSmallIcon(android.R.drawable.stat_sys_upload_done)
            .setAutoCancel(true)
            .build()
        manager.notify(notification.identifier, notification.typeID, built)
    }

    override fun cancelNotification(identifier: String, typeID: Int) {
        getSystemService(NotificationManager::class.java).cancel(identifier, typeID)
    }

    /**
     * Force core logs to a file we can tail. CommandLog subscription
     * cannot deliver during box Initialize (GetDefaultLogLevel
     * returns ErrInvalid while instance==nil, killing the stream
     * before saved lines are sent), so a hang in Initialize leaves
     * no core log at all without this.
     */
    @Volatile private var coreLogVerbose = false

    private fun withCoreLogOutput(configJson: String): String {
        return try {
            val root = JSONObject(configJson)
            val log = root.optJSONObject("log") ?: JSONObject()
            // Compiled level already caps at info unless the user
            // enabled verbose logs; mirror it for UI forwarding.
            val level = log.optString("level", "info")
            coreLogVerbose = level == "debug" || level == "trace"
            val coreLog = File(filesDir, "core.log")
            try { coreLog.writeText("") } catch (_: Exception) {}
            log.put("output", coreLog.absolutePath)
            root.put("log", log)
            root.toString()
        } catch (e: Throwable) {
            stageLog("withCoreLogOutput failed: ${e.message}", "warn")
            configJson
        }
    }

    /**
     * Dump the core.log tail into the UI log. [level] grades
     * the title line by cause: routine diagnostics (still
     * starting) are info, genuine failures (start failed,
     * watchdog timeout) are warn. The tail lines themselves
     * keep their info forwarding either way.
     */
    private fun emitCoreLogTail(reason: String, level: String = "info") {
        try {
            val coreLog = File(filesDir, "core.log")
            if (!coreLog.exists()) {
                stageLog("core.log missing ($reason)", level)
                return
            }
            val lines = coreLog.readLines()
            stageLog(
                "core.log tail ($reason) totalLines=${lines.size}",
                level,
            )
            lines
                .filter { line ->
                    coreLogVerbose ||
                        (!line.contains(" DEBUG[") &&
                            !line.contains(" TRACE["))
                }
                .takeLast(80)
                .forEach { line ->
                    KernelEvents.emitLog("info", "[core-file] $line")
                }
        } catch (e: Throwable) {
            stageLog("emitCoreLogTail failed: ${e.message}", "warn")
        }
    }

    // ---- CommandClient 订阅（日志/状态/连接/分组） ----
    // Core logs do NOT arrive via PlatformInterface (writeLog was
    // removed in libbox 1.14) nor writeDebugMessage (debug only):
    // the official client subscribes through a CommandClient
    // after the service started. We do the same: subscribing
    // before startOrReloadService returns (daemon not STARTED)
    // kills the status/connections/groups streams while the log
    // stream may survive, which zeroed insights after reconnect
    // and made urlTest fail with "invalid argument". Startup
    // progress before running is covered by the core.log tail.
    private data class ConnSnapshot(
        val uplinkTotal: Long,
        val downlinkTotal: Long,
        val closed: Boolean,
        // Attribution metadata, diffed so a type=1 update is
        // forwarded when it changes even without traffic.
        val domain: String,
        val outbound: String,
        val chain: List<String>,
        val rule: String,
    )

    private val connectionStoreLock = Any()
    private var connectionStore: Connections? = null
    private val connectionSnapshot = mutableMapOf<String, ConnSnapshot>()

    // Package -> display label cache for connection source apps.
    // Only touched under connectionStoreLock (writeConnectionEvents),
    // so a plain map is safe; capped like the UID package cache.
    private val appLabelCache = mutableMapOf<String, String>()

    private fun appLabel(packageName: String): String {
        appLabelCache[packageName]?.let { return it }
        val label = try {
            val info = packageManager.getApplicationInfo(packageName, 0)
            packageManager.getApplicationLabel(info).toString()
        } catch (_: Exception) {
            ""
        }
        if (appLabelCache.size > 512) appLabelCache.clear()
        appLabelCache[packageName] = label
        return label
    }

    /** Drop the connection store/snapshot so a new session (or
     *  a reconnect after disconnect) never diffs against the
     *  previous session's connections. */
    private fun resetConnectionStore() {
        synchronized(connectionStoreLock) {
            connectionStore = null
            connectionSnapshot.clear()
        }
    }

    private fun isCurrentLogClient(generation: Int, instanceId: Int): Boolean =
        generation == logClientGeneration.get() &&
            instanceId == logClientInstanceId.get()

    /**
     * One handler per (session generation, client instance).
     * Callbacks from a torn-down session or a replaced client
     * are ignored, so a late disconnected/writeStatus can
     * neither kill nor mark ready its successor.
     */
    private fun newLogClientHandler(
        generation: Int,
        instanceId: Int,
    ): CommandClientHandler = object : CommandClientHandler {
        override fun connected() {
            if (!isCurrentLogClient(generation, instanceId)) return
            stageLog("logClient connected gen=$generation")
        }

        override fun disconnected(message: String) {
            if (!isCurrentLogClient(generation, instanceId)) return
            val wasReady: Boolean
            val attempt: Int
            synchronized(logClientLock) {
                if (!isCurrentLogClient(generation, instanceId)) return
                wasReady = logClientReady
                logClientReady = false
                attempt = logClientAttempt
            }
            resetConnectionStore()
            val retryWanted = logClientWanted && state == "running"
            stageLog(
                "logClient disconnected gen=$generation " +
                    "wasReady=$wasReady: $message",
                if (retryWanted) "warn" else "debug",
            )
            // Only a wanted, running session retries; a
            // disconnect during stop/reload is expected and the
            // next session subscribes after it reaches running.
            if (retryWanted) {
                scheduleLogClientRetry(
                    generation,
                    logClientRetryDelayMs(attempt),
                    replacePending = true,
                )
            }
        }

        override fun setDefaultLogLevel(level: Int) {
            if (!isCurrentLogClient(generation, instanceId)) return
            // Deliberately NOT ready: the log stream coming up
            // says nothing about status/connections/groups.
            // Ready is set by the first writeStatus frame.
            stageLog(
                "logClient log level=$level gen=$generation",
                "debug",
            )
        }

        override fun clearLogs() {
        }

        override fun writeLogs(messageList: List<LogEntry>) {
            if (!isCurrentLogClient(generation, instanceId)) return
            for (entry in messageList) {
                // sing-box levels: panic0 fatal1 error2 warn3
                // info4 debug5 trace6. Debug/trace used to be
                // relabeled info and flood the UI; drop them
                // unless verbose logs are on.
                if (entry.level >= 5 && !coreLogVerbose) continue
                val level = when (entry.level) {
                    0, 1, 2 -> "error"
                    3 -> "warn"
                    5 -> "debug"
                    6 -> "trace"
                    else -> "info"
                }
                KernelEvents.emitLog(level, "[core] ${entry.message}")
            }
        }

        override fun writeStatus(message: StatusMessage) {
            if (!isCurrentLogClient(generation, instanceId)) return
            var firstFrame = false
            synchronized(logClientLock) {
                if (!isCurrentLogClient(generation, instanceId)) return
                firstFrame = !firstStatusSeen
                firstStatusSeen = true
                logClientReady = true
                // Healthy: a pending no-first-frame retry must
                // never disconnect this client.
                logClientRetryFuture?.cancel(false)
                logClientRetryFuture = null
            }
            if (firstFrame) {
                stageLog(
                    "logClient 首帧 status gen=$generation " +
                        "connectionsIn=${message.connectionsIn} " +
                        "connectionsOut=${message.connectionsOut}",
                )
            }
            KernelState.uplinkBytes = message.uplinkTotal
            KernelState.downlinkBytes = message.downlinkTotal
            KernelState.uplinkBps = message.uplink
            KernelState.downlinkBps = message.downlink
            KernelState.connectionsIn = message.connectionsIn
            KernelState.connectionsOut = message.connectionsOut
            updateNotification()
            KernelEvents.emitTraffic(
                mapOf(
                    "uplinkBytes" to message.uplinkTotal,
                    "downlinkBytes" to message.downlinkTotal,
                    "uplinkBps" to message.uplink,
                    "downlinkBps" to message.downlink,
                    "connectionsIn" to message.connectionsIn,
                    "connectionsOut" to message.connectionsOut,
                    // 1 s status cadence doubles as the CPU
                    // sampling interval (process jiffies diff).
                    "cpuPercent" to CpuSampler.sample(),
                ),
            )
        }

        override fun writeGroups(message: List<OutboundGroup>) {
            if (!isCurrentLogClient(generation, instanceId)) return
            var firstFrame = false
            synchronized(logClientLock) {
                if (!isCurrentLogClient(generation, instanceId)) return
                firstFrame = !firstGroupsSeen
                firstGroupsSeen = true
            }
            if (firstFrame) {
                stageLog(
                    "logClient 首帧 groups gen=$generation " +
                        "groups=${message.size} " +
                        "items=${message.sumOf { it.items.size }}",
                )
            }
            // Through-proxy urltest delays per node, forwarded to
            // Dart which maps tags back to node ids and persists
            // them as urltest latencies.
            KernelEvents.emitGroups(
                message.map { group ->
                    mapOf<String, Any?>(
                        "tag" to group.tag,
                        "type" to group.type,
                        "selected" to group.selected,
                        "items" to group.items.map { item ->
                            mapOf<String, Any?>(
                                "tag" to item.tag,
                                "type" to item.type,
                                "urlTestDelayMs" to item.urlTestDelay,
                                "urlTestTimeSec" to item.urlTestTime,
                            )
                        },
                    )
                },
            )
        }

        override fun writeOutbounds(message: List<OutboundGroupItem>) {
        }

        override fun initializeClashMode(modeList: List<String>, currentMode: String) {
        }

        override fun updateClashMode(newMode: String) {
        }

        override fun writeConnectionEvents(events: ConnectionEvents?) {
            // 1.15: ConnectionEvents is an opaque batch; apply it to
            // a libbox Connections store and diff snapshots to
            // synthesize the new/update/closed events Dart aggregates.
            if (events == null) return
            if (!isCurrentLogClient(generation, instanceId)) return
            synchronized(connectionStoreLock) {
                if (!isCurrentLogClient(generation, instanceId)) return
                val store = connectionStore
                    ?: checkNotNull(newConnections()).also { connectionStore = it }
                try {
                    store.applyEvents(events)
                } catch (e: Throwable) {
                    stageLog("applyEvents failed: ${e.message}", "warn")
                    return
                }
                val page = try {
                    // Query(state, order, search, limit), verified
                    // against sing-box v1.15.0-beta.7
                    // experimental/libbox/command_connections.go:
                    // state 0 = all, order 0 = by date, and limit
                    // only truncates when > 0, so 0 = unlimited.
                    // (DNS outbounds are filtered by Query itself.)
                    store.query(0, 0, "", 0)
                } catch (e: Throwable) {
                    stageLog(
                        "connections query failed: ${e.message}",
                        "warn",
                    )
                    return
                }
                var firstFrame = false
                synchronized(logClientLock) {
                    if (isCurrentLogClient(generation, instanceId)) {
                        firstFrame = !firstConnectionsSeen
                        firstConnectionsSeen = true
                    }
                }
                if (firstFrame) {
                    stageLog(
                        "logClient 首帧 connections gen=$generation " +
                            "items=${page.items.size}",
                    )
                }
                val out = mutableListOf<Map<String, Any?>>()
                val seen = mutableSetOf<String>()
                for (conn in page.items) {
                    seen.add(conn.id)
                    val prev = connectionSnapshot[conn.id]
                    val closed = conn.closedAt != 0L
                    val type = when {
                        prev == null -> 0
                        closed && !prev.closed -> 2
                        else -> 1
                    }
                    val uplinkDelta =
                        (conn.uplinkTotal - (prev?.uplinkTotal ?: 0L)).coerceAtLeast(0L)
                    val downlinkDelta =
                        (conn.downlinkTotal - (prev?.downlinkTotal ?: 0L)).coerceAtLeast(0L)
                    // Metadata can change under a live id (a NEW or
                    // CLOSED batch replaces the stored connection):
                    // forward type=1 updates on domain/outbound/
                    // chain/rule changes too, not only on traffic
                    // deltas, or insights keep the stale attribution.
                    val metadataChanged = prev != null &&
                        (prev.domain != conn.domain ||
                            prev.outbound != conn.outbound ||
                            prev.chain != conn.chain ||
                            prev.rule != conn.rule)
                    if (type != 1 || uplinkDelta > 0 ||
                        downlinkDelta > 0 || metadataChanged
                    ) {
                        fun event(eventType: Int, up: Long, down: Long) =
                            mapOf<String, Any?>(
                                "type" to eventType,
                                "id" to conn.id,
                                "uplinkDelta" to up,
                                "downlinkDelta" to down,
                                "outbound" to conn.outbound,
                                "outboundType" to conn.outboundType,
                                // Outbound chain final→outward
                                // ([node, pool]): conn.outbound alone
                                // is the selected node, so without
                                // the chain Dart cannot attribute a
                                // hit to the pool/policy that routed
                                // it (every proxied policy read as
                                // zero-hit). Chain head (last) is
                                // the route rule's outbound tag.
                                // Binding: Go's ChainList []string
                                // field is not exposed; the Chain()
                                // StringIterator accessor becomes a
                                // List<String> property `chain`
                                // under sing-ffi (same shape as
                                // group.items / options.includePackage).
                                "chain" to conn.chain,
                                "rule" to conn.rule,
                                "domain" to conn.domain,
                                "destination" to conn.destination,
                                "network" to conn.network,
                                // Source identity for 洞察 (per-app /
                                // internal / LAN-device attribution):
                                // source address, accepting inbound
                                // and authenticated user, plus the
                                // resolved originating process. The
                                // compiler emits route.find_process
                                // so the kernel populates processInfo
                                // (packageNames = real source app on
                                // TUN). Binding names follow the
                                // sing-ffi shape of the fields above
                                // (Go Source/Inbound/InboundType/User
                                // -> lower-camel properties;
                                // ProcessInfo is a nested object whose
                                // PackageNames() StringIterator
                                // accessor becomes a List<String>
                                // property, like conn.chain; Go
                                // ProcessID/UserID keep the capital
                                // ID in Kotlin: processID/userID,
                                // verified against official
                                // sing-box-for-android Connection.kt
                                // (unlike ConnectionOwner.UserId ->
                                // userId). ProcessInfo is a value
                                // struct, not nullable; presence is
                                // conn.hasProcessInfo.
                                "source" to conn.source,
                                "inbound" to conn.inbound,
                                "inboundType" to conn.inboundType,
                                "user" to conn.user,
                                "processInfo" to if (!conn.hasProcessInfo) null else conn.processInfo.let { info ->
                                    mapOf<String, Any?>(
                                        "processId" to info.processID,
                                        "userId" to info.userID,
                                        "userName" to info.userName,
                                        "processPath" to info.processPath,
                                        "packageNames" to info.packageNames,
                                        // Display labels parallel to
                                        // packageNames ("" when the
                                        // label cannot be read), so
                                        // Dart never has to load the
                                        // full installed-app list (with
                                        // icons) just to name a source.
                                        "appNames" to info.packageNames.map {
                                            appLabel(it)
                                        },
                                    )
                                },
                            )
                        out.add(event(type, uplinkDelta, downlinkDelta))
                        // First seen already closed (short-lived
                        // connection between batches): follow with a
                        // closed event or Dart keeps it "active"
                        // forever.
                        if (prev == null && closed) {
                            out.add(event(2, 0L, 0L))
                        }
                    }
                    connectionSnapshot[conn.id] = ConnSnapshot(
                        uplinkTotal = conn.uplinkTotal,
                        downlinkTotal = conn.downlinkTotal,
                        closed = closed,
                        domain = conn.domain,
                        outbound = conn.outbound,
                        chain = conn.chain,
                        rule = conn.rule,
                    )
                }
                // Closed connections age out of the store after 5min;
                // drop snapshot entries no longer present.
                connectionSnapshot.keys.retainAll(seen)
                if (out.isNotEmpty()) {
                    KernelEvents.emitConnections(out)
                }
            }
        }
    }

    /**
     * Tear down any previous subscription before a start/reload
     * (and on stop): disconnect the old client, reset ready and
     * first-frame marks, bump the generation so late callbacks
     * are ignored, and clear the connection store. Does not
     * subscribe: that only happens after running.
     */
    private fun teardownLogClientSession() {
        val oldClient: CommandClient?
        synchronized(logClientLock) {
            logClientWanted = false
            logClientReady = false
            firstStatusSeen = false
            firstGroupsSeen = false
            firstConnectionsSeen = false
            logClientAttempt = 0
            logClientRetryFuture?.cancel(false)
            logClientRetryFuture = null
            logClientGeneration.incrementAndGet()
            logClientInstanceId.incrementAndGet()
            oldClient = logClient
            logClient = null
        }
        KernelActions.urlTestGroup = null
        KernelActions.selectOutbound = null
        resetConnectionStore()
        try {
            oldClient?.disconnect()
        } catch (_: Throwable) {
        }
    }

    private fun prepareLogClientSession() = teardownLogClientSession()

    private fun disconnectLogClient() = teardownLogClientSession()

    /**
     * Create the full subscription. Called only after
     * startOrReloadService returned and the state is running,
     * so the daemon instance is STARTED and the streams live.
     */
    private fun connectLogClient() {
        val generation: Int
        synchronized(logClientLock) {
            logClientWanted = true
            logClientAttempt = 0
            generation = logClientGeneration.get()
        }
        connectLogClientAttempt(generation, 0)
    }

    /** Backoff between subscription retries, capped at 30 s. */
    private fun logClientRetryDelayMs(attempt: Int): Long = when (attempt) {
        0 -> 2_000L
        1 -> 4_000L
        2 -> 8_000L
        3 -> 16_000L
        else -> 30_000L
    }

    /**
     * Schedule one retry (deduplicated; [replacePending] lets a
     * disconnect pull an already-scheduled watchdog retry
     * earlier). No-ops unless the session is wanted, running,
     * current and not yet ready, so a healthy client is never
     * torn down by a stale schedule.
     */
    private fun scheduleLogClientRetry(
        generation: Int,
        delayMs: Long,
        replacePending: Boolean = false,
    ) {
        synchronized(logClientLock) {
            if (!logClientWanted || logClientReady ||
                generation != logClientGeneration.get() ||
                state != "running"
            ) {
                return
            }
            val pending = logClientRetryFuture
            if (pending != null && !pending.isDone) {
                if (!replacePending) return
                pending.cancel(false)
            }
            logClientRetryFuture = healExecutor.schedule({
                synchronized(logClientLock) {
                    logClientRetryFuture = null
                }
                retryLogClient(generation)
            }, delayMs, TimeUnit.MILLISECONDS)
        }
    }

    private fun retryLogClient(generation: Int) {
        val attempt: Int
        synchronized(logClientLock) {
            if (!logClientWanted || logClientReady ||
                generation != logClientGeneration.get() ||
                state != "running"
            ) {
                return
            }
            attempt = ++logClientAttempt
        }
        stageLog(
            "logClient 还没收到内核数据，正在重新订阅 " +
                "attempt=$attempt gen=$generation",
            if (attempt <= 2) "info" else "debug",
        )
        connectLogClientAttempt(generation, attempt)
    }

    /**
     * RPC gate for urlTest/selectOutbound: before running, before
     * the first status frame, or from a superseded session the
     * daemon answers "invalid argument", which used to surface
     * as a fake failure. Skip the RPC and report false instead.
     */
    private fun logClientRpcReady(
        generation: Int,
        client: CommandClient,
    ): Boolean =
        state == "running" && logClientReady &&
            generation == logClientGeneration.get() &&
            logClient === client

    private fun connectLogClientAttempt(generation: Int, attempt: Int) {
        val instanceId: Int
        val oldClient: CommandClient?
        synchronized(logClientLock) {
            if (!logClientWanted || logClientReady ||
                generation != logClientGeneration.get() ||
                state != "running"
            ) {
                return
            }
            instanceId = logClientInstanceId.incrementAndGet()
            oldClient = logClient
            logClient = null
        }
        // The ready check above ran under the lock, so this only
        // ever disconnects a dead/not-yet-ready client.
        try {
            oldClient?.disconnect()
        } catch (_: Throwable) {
        }
        val client = try {
            val options = CommandClientOptions(
                commands = listOf(
                    CommandLog,
                    CommandStatus,
                    CommandConnections,
                    CommandGroup,
                ),
                // Traffic rates/totals + connection events for the
                // dashboard, insights and hit analysis. StatusInterval
                // 1s: Uplink/Downlink are bytes-per-interval (== B/s).
                statusInterval = 1_000_000_000L,
            )
            checkNotNull(
                newCommandClient(
                    newLogClientHandler(generation, instanceId),
                    options,
                ),
            )
        } catch (e: Throwable) {
            stageLog(
                "logClient create failed gen=$generation " +
                    "attempt=$attempt: ${e.message}",
                if (attempt == 0) "warn" else "debug",
            )
            scheduleLogClientRetry(
                generation,
                logClientRetryDelayMs(attempt),
            )
            return
        }
        synchronized(logClientLock) {
            if (!logClientWanted ||
                generation != logClientGeneration.get()
            ) {
                // Superseded while creating; do not install.
                try {
                    client.disconnect()
                } catch (_: Throwable) {
                }
                return
            }
            logClient = client
        }
        // Manual urltest sweep trigger for the Dart speed test.
        KernelActions.urlTestGroup = { groupTag ->
            if (!logClientRpcReady(generation, client)) {
                stageLog(
                    "urlTest 跳过：内核还没就绪 state=$state " +
                        "ready=$logClientReady gen=$generation " +
                        "currentGen=${logClientGeneration.get()}",
                    "debug",
                )
                false
            } else {
                try {
                    client.urlTest(groupTag)
                    true
                } catch (e: Throwable) {
                    stageLog(
                        "urlTest failed state=$state " +
                            "ready=$logClientReady gen=$generation: " +
                            "${e.message}",
                        "warn",
                    )
                    false
                }
            }
        }
        // Live manual switch without a config reload. Binding
        // verified against sing-box v1.15.0-beta.7 libbox:
        // Go CommandClient.SelectOutbound(groupTag,
        // outboundTag) error -> sing-ffi Kotlin
        // selectOutbound(groupTag, outboundTag), same naming
        // rule as URLTest -> urlTest above. Only selector
        // groups accept it; anything else throws and the Dart
        // side falls back to a hot reload.
        KernelActions.selectOutbound = { groupTag, outboundTag ->
            if (!logClientRpcReady(generation, client)) {
                stageLog(
                    "selectOutbound 跳过：内核还没就绪 state=$state " +
                        "ready=$logClientReady gen=$generation " +
                        "currentGen=${logClientGeneration.get()}",
                    "debug",
                )
                false
            } else {
                try {
                    client.selectOutbound(groupTag, outboundTag)
                    true
                } catch (e: Throwable) {
                    stageLog(
                        "selectOutbound failed state=$state " +
                            "ready=$logClientReady gen=$generation: " +
                            "${e.message}",
                        "warn",
                    )
                    false
                }
            }
        }
        Thread({
            try {
                client.connect()
                if (attempt == 0 &&
                    isCurrentLogClient(generation, instanceId)
                ) {
                    stageLog("logClient connect returned gen=$generation")
                }
            } catch (e: Throwable) {
                if (isCurrentLogClient(generation, instanceId) &&
                    !logClientReady
                ) {
                    stageLog(
                        "logClient connect failed gen=$generation " +
                            "attempt=$attempt: ${e.message}",
                        if (attempt == 0) "warn" else "debug",
                    )
                    scheduleLogClientRetry(
                        generation,
                        logClientRetryDelayMs(attempt),
                    )
                }
            }
        }, "skylane-log-client").start()
        // No-first-frame watchdog: connect() returning normally
        // is not proof the streams live. If no writeStatus frame
        // arrives within 5 s (then backoff), resubscribe.
        scheduleLogClientRetry(
            generation,
            logClientRetryDelayMs(attempt).coerceAtLeast(5_000L),
        )
    }

    // ---- BoxService.Host (core callbacks, official structure) ----

    override fun onServiceStop() {
        stageLog("serviceStop callback from core state=$state")
        val config = lastRunningConfig ?: BootState.savedConfig(this)
        if (!userStopRequested.get() && state == "running" && config != null) {
            // Core stopped on its own while running (crash /
            // fatal error): self-heal with bounded backoff
            // instead of silently dropping the tunnel.
            scheduleAutoRestart(config, "内核异常停止")
        } else {
            requestStop(suppressHeal = false)
        }
    }

    override fun onServiceReload() {
        // Official reloads the profile and startOrReloadService;
        // our config source is the last running config.
        val config = lastRunningConfig ?: BootState.savedConfig(this)
        stageLog("serviceReload requested by core state=$state")
        if (config != null && state == "running") {
            startWithConfig(config)
        }
    }

    override fun systemProxyStatus(): SystemProxyStatus =
        SystemProxyStatus(
            available = systemProxyAvailable,
            enabled = systemProxyAvailable && systemProxyEnabled,
        )

    override fun setSystemProxyEnabled(enabled: Boolean) {
        if (systemProxyEnabled == enabled) return
        systemProxyEnabled = enabled
        stageLog("systemProxyEnabled=$enabled")
        // Official reloads the service so openTun re-runs with the
        // new proxy setting; reuse the running config.
        val config = lastRunningConfig
        if (state == "running" && config != null) {
            startWithConfig(config)
        }
    }

    override fun onDebugMessage(message: String) {
        Log.d(TAG, message)
        KernelEvents.emitLog("debug", "[core] $message")
    }
}
