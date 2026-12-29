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
import android.net.IpPrefix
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
 * libbox API 已按 sing-box v1.15.0-beta.6 的 sing-ffi 生成绑定逐项核对
 * （PlatformInterface 29 方法、切片/List 代替迭代器、顶层函数代替
 * Libbox 类、LocalDNSTransport 为 suspend 函数）；升级内核版本时须
 * 重新核对，见 docs/kernel-integration.md。
 */
class SkyLaneVpnService : VpnService(), PlatformInterfaceWrapper, BoxService.Host {

    companion object {
        private const val TAG = "SkyLaneVpnService"
        const val ACTION_START = "com.skylane.app.action.START"
        const val ACTION_STOP = "com.skylane.app.action.STOP"
        const val EXTRA_CONFIG_JSON = "configJson"
        const val EXTRA_PROFILE_NAME = "profileName"
        private const val NOTIFICATION_ID = 1001
        private const val CHANNEL_ID = "skylane_vpn"
        private const val CORE_CHANNEL_ID = "skylane_core"
        // Shared across service instances: a stop/start cycle can
        // recreate the service while the old core thread is still
        // hung in startOrReloadService; an instance-level guard
        // then lets a second start run concurrently.
        private val startGuard = AtomicBoolean(false)
        private val startGeneration = AtomicInteger(0)

        // Latest config requested while a start/reload was already
        // in flight (e.g. switching scenes twice quickly). The old
        // behaviour dropped it, so the kernel kept the previous
        // scene while the UI showed the new one. Applied as soon
        // as the in-flight start returns.
        @Volatile private var pendingConfig: String? = null
        @Volatile private var pendingProfileName: String? = null
        @Volatile private var pendingIsReload: Boolean = false

        // Explicit user/system stop suppresses crash self-healing;
        // cleared on every fresh start request. Shared across
        // service instances like startGuard.
        private val userStopRequested = AtomicBoolean(false)
    }

    // Delayed auto-restart / stable-run budget reset. Daemon so a
    // pending restart never keeps the process alive on its own;
    // the foreground service + START_STICKY do that.
    private val healExecutor = Executors.newSingleThreadScheduledExecutor { runnable ->
        Thread(runnable, "skylane-heal").apply { isDaemon = true }
    }
    @Volatile private var lastRunningConfig: String? = null

    // Kernel start/stop run here, never on the main thread:
    // startOrReloadService blocks until sing-box is up (TUN setup,
    // interface monitor, DNS), and the default-network callback is
    // delivered on the main looper — blocking main while the core
    // waits for interface updates can deadlock into a permanent
    // "启动中". A single thread also serializes start/stop.
    private val coreExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "skylane-core").apply { isDaemon = true }
    }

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
    private var logClient: CommandClient? = null
    @Volatile private var logClientWanted = false
    @Volatile private var logClientReady = false
    private val logClientGeneration = AtomicInteger(0)
    private var tunFd: ParcelFileDescriptor? = null

    @Volatile
    var state: String = "stopped"
        private set

    @Volatile
    var profileName: String? = null
        private set

    @Volatile
    var startedAtEpochMs: Long = 0L
        private set

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                userStopRequested.set(false)
                val config = intent.getStringExtra(EXTRA_CONFIG_JSON)
                profileName = intent.getStringExtra(EXTRA_PROFILE_NAME)
                if (config.isNullOrBlank()) {
                    setState("error", "missing config")
                    stopSelf()
                } else {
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
                    stageLog("always-on restart: resuming saved config")
                    startWithConfig(saved)
                } else {
                    stageLog("null intent with no saved config; stopping")
                    stopSelf()
                }
            }
            ACTION_STOP -> {
                userStopRequested.set(true)
                if (state == "stopped") {
                    stopSelf()
                } else {
                    // Never queue behind a hung startCore on the
                    // single-thread executor: closeService() must
                    // reach Go to interrupt the start.
                    Thread({ stopCore() }, "skylane-stop").start()
                }
            }
        }
        return START_STICKY
    }

    /** Foreground promotion on main thread; core start on executor. */
    private fun startWithConfig(
        config: String,
        isRollback: Boolean = false,
        forceReload: Boolean = false,
    ) {
        // A start while already running is a hot reload: its
        // success/failure must emit the 配置已应用 / 配置已回滚
        // marker the Dart engine's reload receipt waits for. A
        // config queued behind a reload keeps that classification
        // even though state has since moved to starting/error.
        val isReload = forceReload || state == "running"
        if (startGuard.get()) {
            // Queue instead of dropping: the newest scene wins.
            pendingConfig = config
            pendingProfileName = profileName
            pendingIsReload = isReload || lastRunningConfig != null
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
        coreExecutor.execute { startCore(config, isRollback, isReload) }
    }

    override fun onRevoke() {
        // User revoked VPN permission / another VPN took over:
        // never self-heal against that.
        userStopRequested.set(true)
        BootState.markStopped(this)
        Thread({ stopCore() }, "skylane-stop").start()
        super.onRevoke()
    }

    override fun onDestroy() {
        Thread({ stopCore() }, "skylane-stop").start()
        super.onDestroy()
    }

    override fun stageLog(message: String) {
        Log.i(TAG, message)
        KernelEvents.emitLog("warn", "[stage] $message")
        try {
            File(filesDir, "kernel-stage.log").appendText(
                "${System.currentTimeMillis()} $message\n",
            )
        } catch (_: Exception) {
        }
    }

    /** Runs on [coreExecutor]; may block while sing-box starts. */
    private fun startCore(
        configJson: String,
        isRollback: Boolean = false,
        isReload: Boolean = false,
    ) {
        if (!startGuard.compareAndSet(false, true)) {
            stageLog("startCore ignored: start already in progress")
            return
        }
        val generation = startGeneration.incrementAndGet()
        val watchdogFired = AtomicBoolean(false)
        // Watchdog: if startOrReloadService never returns, surface
        // an error and interrupt the Go start via closeService()
        // instead of hanging in 启动中 forever.
        val watchdog = Executors.newSingleThreadScheduledExecutor()
        watchdog.schedule({
            // Log unconditionally: a stop/start cycle may have
            // moved state on, which previously made the watchdog
            // silently skip interrupting a hung start.
            stageLog(
                "watchdog fired gen=$generation currentGen=${startGeneration.get()} " +
                    "guard=${startGuard.get()} state=$state",
            )
            emitCoreLogTail("watchdog")
            if (startGuard.get() && generation == startGeneration.get() && state != "running") {
                stageLog("watchdog: startOrReloadService >25s, interrupting")
                watchdogFired.set(true)
                Thread({
                    try { boxService.closeService() } catch (_: Throwable) {}
                }, "skylane-watchdog-stop").start()
            }
        }, 25, TimeUnit.SECONDS)
        watchdog.schedule({
            if (generation == startGeneration.get() && state == "starting") {
                emitCoreLogTail("starting-8s")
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
            connectLogClient()
            stageLog("commandServer ready, startOrReloadService")
            boxService.startOrReload(withCoreLogOutput(configJson))
            if (watchdogFired.get()) {
                // closeService() interrupted a hung start; a late
                // return is not a running kernel.
                throw IllegalStateException("内核启动超时（25s），已中断")
            }
            startedAtEpochMs = System.currentTimeMillis()
            lastRunningConfig = configJson
            // Proven running: promote to last-known-good for boot
            // recovery and future start-failure rollback.
            BootState.promoteToKnownGood(this, configJson, profileName)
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
            stageLog("startCore failed: ${e.javaClass.simpleName}: ${e.message}")
            emitCoreLogTail("start-failed")
            Log.e(TAG, "start core failed", e)
        } finally {
            startGuard.set(false)
            watchdog.shutdown()
        }
        // Post-start bookkeeping runs after the guard is released
        // so rollback / queued configs can start immediately.
        val queued = pendingConfig
        val queuedName = pendingProfileName
        val queuedIsReload = pendingIsReload
        pendingConfig = null
        pendingProfileName = null
        pendingIsReload = false
        when {
            userStopRequested.get() -> {
                if (failure != null) {
                    setState("error", failure!!.message ?: failure.javaClass.simpleName)
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                }
            }
            queued != null -> {
                // A scene switch queued during this start is the
                // newest intent; it wins over rollback.
                profileName = queuedName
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
            stageLog("start failed; rolling back to last-known-good config")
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
            stageLog("auto-restart budget exhausted; giving up: $reason")
            setState("error", "$reason；自动重启次数已用完，请手动重连")
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return
        }
        stageLog("auto-restart in ${delayMs}ms: $reason")
        setState("starting", "$reason，${delayMs / 1000} 秒后自动重启…")
        healExecutor.schedule({
            if (userStopRequested.get() || state == "running") return@schedule
            // Clean half-dead core/TUN state before restarting.
            try { boxService.closeService() } catch (_: Throwable) {}
            try { tunFd?.close() } catch (_: Exception) {}
            tunFd = null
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
        KernelState.startedAtEpochMs = startedAtEpochMs
        KernelEvents.emitState(newState, message)
    }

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
        return builder
            .setContentTitle("SkyLane")
            .setContentText(profileName ?: "VPN running")
            .setSmallIcon(android.R.drawable.stat_sys_upload_done)
            .setContentIntent(openIntent)
            .addAction(
                android.R.drawable.ic_media_pause,
                "停止",
                stopIntent,
            )
            .setOngoing(true)
            .build()
    }

    // ---- PlatformInterface（libbox 回调） ----

    override fun autoDetectInterfaceControl(fd: Int) {
        // 出站 socket 绕过 TUN，防止回环。
        // Official client ignores the result; throwing here turns
        // a transient protect failure into a fatal dial error.
        if (!protect(fd)) {
            stageLog("autoDetectInterfaceControl protect($fd) returned false")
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
            builder.setMetered(false)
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
                        stageLog("excludeRoute4 failed: ${e.message}")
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
                        stageLog("excludeRoute6 failed: ${e.message}")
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
            stageLog("withCoreLogOutput failed: ${e.message}")
            configJson
        }
    }

    private fun emitCoreLogTail(reason: String) {
        try {
            val coreLog = File(filesDir, "core.log")
            if (!coreLog.exists()) {
                stageLog("core.log missing ($reason)")
                return
            }
            val lines = coreLog.readLines()
            stageLog("core.log tail ($reason) totalLines=${lines.size}")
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
            stageLog("emitCoreLogTail failed: ${e.message}")
        }
    }

    // ---- CommandClient 日志订阅 ----
    // Core logs do NOT arrive via PlatformInterface (writeLog was
    // removed in libbox 1.14) nor writeDebugMessage (debug only):
    // the official client subscribes CommandLog through a
    // CommandClient. Without this the UI log shows only our stage
    // lines and the core's own startup progress/errors are invisible
    // exactly when startOrReloadService hangs.
    private data class ConnSnapshot(
        val uplinkTotal: Long,
        val downlinkTotal: Long,
        val closed: Boolean,
    )

    private val connectionStoreLock = Any()
    private var connectionStore: Connections? = null
    private val connectionSnapshot = mutableMapOf<String, ConnSnapshot>()

    private val logClientHandler = object : CommandClientHandler {
        override fun connected() {
            stageLog("logClient connected")
        }

        override fun disconnected(message: String) {
            stageLog("logClient disconnected: $message")
            logClientReady = false
            // Expected while box is still initializing: instance is
            // nil until newInstance returns, GetDefaultLogLevel
            // fails with ErrInvalid and libbox kills the stream.
            // Retry until it succeeds (official client only connects
            // after service started; we retry to also catch Start).
            scheduleLogClientRetry()
        }

        override fun setDefaultLogLevel(level: Int) {
            logClientReady = true
            stageLog("logClient ready level=$level")
        }

        override fun clearLogs() {
        }

        override fun writeLogs(messageList: List<LogEntry>) {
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
            KernelState.uplinkBytes = message.uplinkTotal
            KernelState.downlinkBytes = message.downlinkTotal
            KernelState.uplinkBps = message.uplink
            KernelState.downlinkBps = message.downlink
            KernelState.connectionsIn = message.connectionsIn
            KernelState.connectionsOut = message.connectionsOut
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
            synchronized(connectionStoreLock) {
                val store = connectionStore
                    ?: checkNotNull(newConnections()).also { connectionStore = it }
                try {
                    store.applyEvents(events)
                } catch (e: Throwable) {
                    stageLog("applyEvents failed: ${e.message}")
                    return
                }
                val page = try {
                    store.query(0, 0, "", 0)
                } catch (e: Throwable) {
                    stageLog("connections query failed: ${e.message}")
                    return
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
                    if (type != 1 || uplinkDelta > 0 || downlinkDelta > 0) {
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
                    connectionSnapshot[conn.id] =
                        ConnSnapshot(conn.uplinkTotal, conn.downlinkTotal, closed)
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

    private fun connectLogClient() {
        logClientWanted = true
        val generation = logClientGeneration.incrementAndGet()
        connectLogClientAttempt(generation, 0)
    }

    private fun scheduleLogClientRetry() {
        if (!logClientWanted || logClientReady) return
        if (state != "starting" && state != "running") return
        val generation = logClientGeneration.get()
        Thread({
            try { Thread.sleep(2000) } catch (_: InterruptedException) { return@Thread }
            if (logClientWanted && !logClientReady &&
                generation == logClientGeneration.get() &&
                (state == "starting" || state == "running")
            ) {
                connectLogClientAttempt(generation, 1)
            }
        }, "skylane-log-retry").start()
    }

    private fun connectLogClientAttempt(generation: Int, attempt: Int) {
        if (!logClientWanted || generation != logClientGeneration.get()) return
        try {
            try { logClient?.disconnect() } catch (_: Throwable) {}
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
            val client = checkNotNull(newCommandClient(logClientHandler, options))
            logClient = client
            // Manual urltest sweep trigger for the Dart speed test.
            KernelActions.urlTestGroup = { groupTag ->
                try {
                    client.urlTest(groupTag)
                    true
                } catch (e: Throwable) {
                    stageLog("urlTest($groupTag) failed: ${e.message}")
                    false
                }
            }
            Thread({
                try {
                    client.connect()
                    if (attempt == 0) stageLog("logClient connect returned")
                } catch (e: Throwable) {
                    stageLog("logClient connect failed: ${e.message}")
                    scheduleLogClientRetry()
                }
            }, "skylane-log-client").start()
        } catch (e: Throwable) {
            stageLog("logClient create failed: ${e.message}")
            scheduleLogClientRetry()
        }
    }

    private fun disconnectLogClient() {
        KernelActions.urlTestGroup = null
        logClientWanted = false
        logClientReady = false
        logClientGeneration.incrementAndGet()
        try {
            logClient?.disconnect()
        } catch (_: Throwable) {}
        logClient = null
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
            Thread({ stopCore() }, "skylane-stop").start()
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
        KernelEvents.emitLog("info", "[core] $message")
    }
}
