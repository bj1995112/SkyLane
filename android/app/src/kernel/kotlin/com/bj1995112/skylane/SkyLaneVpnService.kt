package com.bj1995112.skylane

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.DnsResolver
import android.os.CancellationSignal
import android.system.ErrnoException
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Handler
import android.os.HandlerThread
import android.net.IpPrefix
import android.net.ProxyInfo
import android.net.VpnService
import android.net.wifi.WifiManager
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.Process
import android.system.OsConstants
import android.util.Log
import io.nekohasekai.libbox.AutoRedirectHandlerRef
import io.nekohasekai.libbox.AutoRedirectSession
import io.nekohasekai.libbox.BridgeOptions
import io.nekohasekai.libbox.BridgeSession
import io.nekohasekai.libbox.CommandClient
import io.nekohasekai.libbox.CommandClientHandler
import io.nekohasekai.libbox.CommandClientOptions
import io.nekohasekai.libbox.CommandConnections
import io.nekohasekai.libbox.CommandGroup
import io.nekohasekai.libbox.CommandLog
import io.nekohasekai.libbox.CommandServer
import io.nekohasekai.libbox.CommandServerHandler
import io.nekohasekai.libbox.CommandStatus
import io.nekohasekai.libbox.ConnectionEvents
import io.nekohasekai.libbox.Connections
import io.nekohasekai.libbox.ConnectionOwner
import io.nekohasekai.libbox.DNSModeDisabled
import io.nekohasekai.libbox.InterfaceTypeCellular
import io.nekohasekai.libbox.InterfaceTypeEthernet
import io.nekohasekai.libbox.InterfaceTypeOther
import io.nekohasekai.libbox.InterfaceTypeWIFI
import io.nekohasekai.libbox.InterfaceUpdateListenerRef
import io.nekohasekai.libbox.LocalDNSExchangeResult
import io.nekohasekai.libbox.LocalDNSLookupResult
import io.nekohasekai.libbox.LocalDNSTransport
import io.nekohasekai.libbox.LogEntry
import io.nekohasekai.libbox.NeighborUpdateListenerRef
import io.nekohasekai.libbox.OutboundGroup
import io.nekohasekai.libbox.OutboundGroupItem
import io.nekohasekai.libbox.OverrideOptions
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.libbox.PlatformUser
import io.nekohasekai.libbox.SetupOptions
import io.nekohasekai.libbox.ShellSession
import io.nekohasekai.libbox.StatusMessage
import io.nekohasekai.libbox.SystemProxyStatus
import io.nekohasekai.libbox.TunOptions
import io.nekohasekai.libbox.WIFIState
import io.nekohasekai.libbox.newCommandClient
import io.nekohasekai.libbox.newCommandServer
import io.nekohasekai.libbox.newConnections
import io.nekohasekai.libbox.setup
import java.io.File
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface as JavaNetworkInterface
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import io.nekohasekai.libbox.NetworkInterface as LibboxNetworkInterface
import io.nekohasekai.libbox.Notification as LibboxNotification
import org.json.JSONObject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asExecutor
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * SkyLane 的 VPN 前台服务：持有 libbox CommandServer，并实现
 * PlatformInterface 把 Android 侧能力（TUN 建立、socket protect、
 * 默认接口监控、接口枚举）回调给 sing-box 内核。
 *
 * libbox API 已按 sing-box v1.15.0-beta.6 的 sing-ffi 生成绑定逐项核对
 * （PlatformInterface 29 方法、切片/List 代替迭代器、顶层函数代替
 * Libbox 类、LocalDNSTransport 为 suspend 函数）；升级内核版本时须
 * 重新核对，见 docs/kernel-integration.md。
 */
class SkyLaneVpnService : VpnService(), PlatformInterface, CommandServerHandler {

    companion object {
        private const val TAG = "SkyLaneVpnService"
        const val ACTION_START = "com.bj1995112.skylane.action.START"
        const val ACTION_STOP = "com.bj1995112.skylane.action.STOP"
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

    private var commandServer: CommandServer? = null
    private var logClient: CommandClient? = null
    @Volatile private var logClientWanted = false
    @Volatile private var logClientReady = false
    private val logClientGeneration = AtomicInteger(0)
    @Volatile private var defaultNetwork: Network? = null
    private var tunFd: ParcelFileDescriptor? = null
    private var setupDone = false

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
    private fun startWithConfig(config: String, isRollback: Boolean = false) {
        if (startGuard.get()) {
            // Queue instead of dropping: the newest scene wins.
            pendingConfig = config
            pendingProfileName = profileName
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
        coreExecutor.execute { startCore(config, isRollback) }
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

    private fun stageLog(message: String) {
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
    private fun startCore(configJson: String, isRollback: Boolean = false) {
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
                    try { commandServer?.closeService() } catch (_: Throwable) {}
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
            captureDefaultNetwork()
            // Official client starts its default-network monitor
            // BEFORE startOrReloadService, independent of the core
            // listener, so a default network is already known (and
            // LocalResolver can use it) when the core asks.
            startNetworkMonitor()
            ensureLibboxSetup()
            val server = commandServer ?: checkNotNull(newCommandServer(this, this)).also {
                it.start()
                commandServer = it
            }
            connectLogClient()
            stageLog("commandServer ready, startOrReloadService")
            server.startOrReloadService(
                withCoreLogOutput(configJson),
                OverrideOptions(
                    autoRedirect = false,
                    includePackage = emptyList(),
                    excludePackage = emptyList(),
                ),
            )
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
        pendingConfig = null
        pendingProfileName = null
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
                startWithConfig(queued)
            }
            failure != null -> handleStartFailure(configJson, isRollback, failure!!)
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
        )
    }

    /**
     * Bounded auto-restart with backoff (2s/5s/15s, max 3 per
     * 10 min, persisted across process death). Used for start
     * failures with no rollback target and for the core stopping
     * unexpectedly while running. Exhaustion surfaces [reason]
     * as the final error instead of looping forever.
     */
    private fun scheduleAutoRestart(configJson: String, reason: String) {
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
            try { commandServer?.closeService() } catch (_: Throwable) {}
            try { tunFd?.close() } catch (_: Exception) {}
            tunFd = null
            startWithConfig(configJson)
        }, delayMs, TimeUnit.MILLISECONDS)
    }

    private fun captureDefaultNetwork() {
        val connectivity = getSystemService(ConnectivityManager::class.java)
        val active = connectivity.activeNetwork
        val caps = active?.let { connectivity.getNetworkCapabilities(it) }
        defaultNetwork = if (caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true) {
            connectivity.allNetworks.firstOrNull { network ->
                connectivity.getNetworkCapabilities(network)
                    ?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) != true
            }
        } else {
            active
        }
        stageLog("defaultNetwork=${defaultNetwork}")
    }

    private fun stopCore() {
        if (state == "stopped") return
        setState("stopping")
        try {
            commandServer?.closeService()
        } catch (e: Throwable) {
            Log.w(TAG, "closeService failed", e)
        }
        try {
            tunFd?.close()
        } catch (_: Exception) {
        }
        tunFd = null
        stopNetworkMonitor()
        disconnectLogClient()
        startedAtEpochMs = 0L
        setState("stopped")
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun ensureLibboxSetup() {
        if (setupDone) return
        val working = File(filesDir, "libbox").apply { mkdirs() }
        val temp = File(cacheDir, "libbox").apply { mkdirs() }
        setup(
            SetupOptions(
                basePath = filesDir.absolutePath,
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
        return builder
            .setContentTitle("SkyLane")
            .setContentText(profileName ?: "VPN running")
            .setSmallIcon(android.R.drawable.stat_sys_upload_done)
            .setContentIntent(openIntent)
            .setOngoing(true)
            .build()
    }

    // ---- PlatformInterface（libbox 回调） ----

    override fun localDNSTransport(): LocalDNSTransport = localResolver

    // Platform local DNS via Android DnsResolver. Returning null
    // left the Go resolver without /etc/resolv.conf on Android;
    // resolving outbound/DNS server domains during box start
    // could then hang before openTun. Official client implements
    // this; we do the same (clean-room).
    private val localResolver = object : LocalDNSTransport {
        override fun raw(): Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q

        override suspend fun exchange(message: ByteArray): LocalDNSExchangeResult {
            stageLog("localDNS exchange bytes=${message.size}")
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                return LocalDNSExchangeResult(message = ByteArray(0), rcode = 2, errno = 0)
            }
            val network = defaultNetwork ?: run {
                captureDefaultNetwork()
                defaultNetwork
            } ?: return LocalDNSExchangeResult(message = ByteArray(0), rcode = 2, errno = 0)
            return suspendCancellableCoroutine { continuation ->
                val signal = CancellationSignal()
                continuation.invokeOnCancellation { signal.cancel() }
                val callback = object : DnsResolver.Callback<ByteArray> {
                    override fun onAnswer(answer: ByteArray, rcode: Int) {
                        if (!continuation.isActive) return
                        continuation.resume(
                            LocalDNSExchangeResult(
                                message = if (rcode == 0) answer else ByteArray(0),
                                rcode = rcode,
                                errno = 0,
                            ),
                        )
                    }
                    override fun onError(error: DnsResolver.DnsException) {
                        if (!continuation.isActive) return
                        val cause = error.cause
                        if (cause is ErrnoException) {
                            continuation.resume(
                                LocalDNSExchangeResult(
                                    message = ByteArray(0), rcode = 0, errno = cause.errno,
                                ),
                            )
                        } else {
                            continuation.resume(
                                LocalDNSExchangeResult(
                                    message = ByteArray(0), rcode = 2, errno = 0,
                                ),
                            )
                        }
                    }
                }
                DnsResolver.getInstance().rawQuery(
                    network,
                    message,
                    DnsResolver.FLAG_NO_RETRY,
                    Dispatchers.IO.asExecutor(),
                    signal,
                    callback,
                )
            }
        }

        override suspend fun lookup(network: String, domain: String): LocalDNSLookupResult {
            stageLog("localDNS lookup $network $domain")
            val net = defaultNetwork ?: run {
                captureDefaultNetwork()
                defaultNetwork
            } ?: return LocalDNSLookupResult(addresses = emptyList(), rcode = 2, errno = 0)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                return suspendCancellableCoroutine { continuation ->
                    val signal = CancellationSignal()
                    continuation.invokeOnCancellation { signal.cancel() }
                    val callback = object : DnsResolver.Callback<Collection<InetAddress>> {
                        override fun onAnswer(answer: Collection<InetAddress>, rcode: Int) {
                            if (!continuation.isActive) return
                            if (rcode == 0) {
                                val addresses = answer.mapNotNull { it.hostAddress }
                                continuation.resume(
                                    LocalDNSLookupResult(
                                        addresses = addresses,
                                        rcode = if (addresses.isEmpty()) 3 else 0,
                                        errno = 0,
                                    ),
                                )
                            } else {
                                continuation.resume(
                                    LocalDNSLookupResult(
                                        addresses = emptyList(), rcode = rcode, errno = 0,
                                    ),
                                )
                            }
                        }
                        override fun onError(error: DnsResolver.DnsException) {
                            if (!continuation.isActive) return
                            val cause = error.cause
                            if (cause is ErrnoException) {
                                continuation.resume(
                                    LocalDNSLookupResult(
                                        addresses = emptyList(), rcode = 0, errno = cause.errno,
                                    ),
                                )
                            } else {
                                continuation.resume(
                                    LocalDNSLookupResult(
                                        addresses = emptyList(), rcode = 2, errno = 0,
                                    ),
                                )
                            }
                        }
                    }
                    when {
                        network.endsWith("4") -> DnsResolver.getInstance().query(
                            net, domain, DnsResolver.TYPE_A,
                            DnsResolver.FLAG_NO_RETRY, Dispatchers.IO.asExecutor(),
                            signal, callback,
                        )
                        network.endsWith("6") -> DnsResolver.getInstance().query(
                            net, domain, DnsResolver.TYPE_AAAA,
                            DnsResolver.FLAG_NO_RETRY, Dispatchers.IO.asExecutor(),
                            signal, callback,
                        )
                        else -> DnsResolver.getInstance().query(
                            net, domain,
                            DnsResolver.FLAG_NO_RETRY, Dispatchers.IO.asExecutor(),
                            signal, callback,
                        )
                    }
                }
            }
            return suspendCancellableCoroutine { continuation ->
                Dispatchers.IO.asExecutor().execute {
                    if (!continuation.isActive) return@execute
                    try {
                        val addresses = net.getAllByName(domain).mapNotNull { it.hostAddress }
                        if (continuation.isActive) {
                            continuation.resume(
                                LocalDNSLookupResult(
                                    addresses = addresses,
                                    rcode = if (addresses.isEmpty()) 3 else 0,
                                    errno = 0,
                                ),
                            )
                        }
                    } catch (e: Exception) {
                        stageLog("localDNS lookup failed: ${e.message}")
                        if (continuation.isActive) {
                            continuation.resume(
                                LocalDNSLookupResult(
                                    addresses = emptyList(), rcode = 2, errno = 0,
                                ),
                            )
                        }
                    }
                }
            }
        }
    }

    override fun usePlatformAutoDetectInterfaceControl(): Boolean = true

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
            for (pkg in includePackages) {
                try {
                    builder.addAllowedApplication(pkg)
                } catch (e: Exception) {
                    Log.w(TAG, "addAllowedApplication($pkg) failed", e)
                }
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
            builder.setHttpProxy(
                ProxyInfo.buildDirectProxy(
                    options.httpProxyServer,
                    options.httpProxyServerPort,
                    options.httpProxyBypassDomain,
                ),
            )
        }

        val fd = builder.establish()
            ?: throw IllegalStateException("VpnService.Builder.establish() returned null")
        stageLog("openTun establish ok fd=${fd.fd}")
        tunFd?.close()
        tunFd = fd
        return fd.fd
    }

    override fun findConnectionOwner(
        ipProtocol: Int,
        sourceAddress: String,
        sourcePort: Int,
        destinationAddress: String,
        destinationPort: Int,
    ): ConnectionOwner {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            error("android: findConnectionOwner requires Android 10+")
        }
        val connectivity = getSystemService(ConnectivityManager::class.java)
        val uid = connectivity.getConnectionOwnerUid(
            ipProtocol,
            InetSocketAddress(sourceAddress, sourcePort),
            InetSocketAddress(destinationAddress, destinationPort),
        )
        if (uid == Process.INVALID_UID) error("android: connection owner not found")
        val packages = packagesForUid(uid)
        return ConnectionOwner(
            userId = uid,
            userName = packages.firstOrNull() ?: "",
            processPath = "",
            processPaths = emptyList(),
            androidPackageNames = packages,
        )
    }

    // Shared system UIDs own dozens of packages; returning them
    // all made every core log line list ~70 package names and
    // cost a PackageManager call per connection. Cache per UID,
    // prefer non-system packages (the ones per-app rules target),
    // cap the list.
    private val uidPackagesCache = mutableMapOf<Int, List<String>>()

    private fun packagesForUid(uid: Int): List<String> {
        synchronized(uidPackagesCache) {
            uidPackagesCache[uid]?.let { return it }
        }
        val all = packageManager.getPackagesForUid(uid)
            ?.toList()?.distinct() ?: emptyList()
        val sorted = all.sortedWith(
            compareBy<String> { pkg ->
                try {
                    val info = packageManager.getApplicationInfo(pkg, 0)
                    if (info.flags and ApplicationInfo.FLAG_SYSTEM != 0) 1 else 0
                } catch (_: Exception) {
                    1
                }
            }.thenBy { it },
        )
        val capped = sorted.take(8)
        synchronized(uidPackagesCache) {
            if (uidPackagesCache.size > 512) uidPackagesCache.clear()
            uidPackagesCache[uid] = capped
        }
        return capped
    }

    // ---- 默认接口监控 ----

    private var interfaceListener: InterfaceUpdateListenerRef? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    private var callbackThread: HandlerThread? = null
    @Volatile private var monitorStarted = false
    @Volatile private var reportedNetwork: Network? = null

    /**
     * Official-client pattern: monitor the underlying (non-VPN)
     * default network independently of the core, started before
     * startOrReloadService. registerDefaultNetworkCallback returns
     * the VPN interface itself since Android P, so use
     * registerBestMatchingNetworkCallback (API 31+) /
     * requestNetwork (28-30) with INTERNET+NOT_RESTRICTED, which
     * excludes VPN networks, on a dedicated callback thread
     * (never the main looper, never the core start thread).
     */
    private fun startNetworkMonitor() {
        if (monitorStarted) return
        monitorStarted = true
        val connectivity = getSystemService(ConnectivityManager::class.java)
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                stageLog("networkCallback onAvailable $network")
                defaultNetwork = network
                reportDefaultInterface(network, "onAvailable")
            }
            override fun onCapabilitiesChanged(
                network: Network,
                capabilities: NetworkCapabilities,
            ) {
                stageLog("networkCallback onCapabilitiesChanged $network")
                reportDefaultInterface(network, "onCapabilitiesChanged")
            }
            override fun onLinkPropertiesChanged(
                network: Network,
                linkProperties: android.net.LinkProperties,
            ) {
                stageLog("networkCallback onLinkPropertiesChanged $network")
                reportDefaultInterface(network, "onLinkPropertiesChanged")
            }
            override fun onLost(network: Network) {
                stageLog("networkCallback onLost $network")
                if (defaultNetwork == network) defaultNetwork = null
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    setUnderlyingNetworks(null)
                }
                // Official/AirLane: report empty interface on lost
                // instead of leaving the core waiting.
                val listener = interfaceListener
                if (listener != null && reportedNetwork == network) {
                    reportedNetwork = null
                    stageLog("updateDefaultInterface <none> index=-1 source=onLost")
                    try {
                        listener.updateDefaultInterface("", -1, false, false)
                    } catch (e: Throwable) {
                        stageLog("updateDefaultInterface(onLost) failed: ${e.message}")
                    }
                }
                reportFallbackInterface("onLost")
            }
        }
        networkCallback = callback
        val request = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
            .build()
        try {
            when {
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.S -> {
                    val thread = HandlerThread("skylane-network").apply { start() }
                    callbackThread = thread
                    connectivity.registerBestMatchingNetworkCallback(
                        request, callback, Handler(thread.looper),
                    )
                    stageLog("networkMonitor registered bestMatching")
                }
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.P -> {
                    val thread = HandlerThread("skylane-network").apply { start() }
                    callbackThread = thread
                    connectivity.requestNetwork(request, callback, Handler(thread.looper))
                    stageLog("networkMonitor registered requestNetwork")
                }
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.O -> {
                    val thread = HandlerThread("skylane-network").apply { start() }
                    callbackThread = thread
                    connectivity.registerDefaultNetworkCallback(
                        callback, Handler(thread.looper),
                    )
                    stageLog("networkMonitor registered default+handler")
                }
                else -> {
                    connectivity.registerDefaultNetworkCallback(callback)
                    stageLog("networkMonitor registered default")
                }
            }
        } catch (e: Throwable) {
            // Missing CHANGE_NETWORK_STATE etc.: fall back to the
            // default callback so the core still gets updates.
            stageLog("networkMonitor register failed: ${e.message}; fallback default")
            try {
                connectivity.registerDefaultNetworkCallback(callback)
            } catch (e2: Throwable) {
                stageLog("networkMonitor fallback failed: ${e2.message}")
            }
        }
    }

    private fun stopNetworkMonitor() {
        if (!monitorStarted) return
        monitorStarted = false
        val connectivity = getSystemService(ConnectivityManager::class.java)
        networkCallback?.let {
            try {
                connectivity.unregisterNetworkCallback(it)
            } catch (_: Exception) {
            }
        }
        networkCallback = null
        callbackThread?.quitSafely()
        callbackThread = null
        reportedNetwork = null
        stageLog("networkMonitor stopped")
    }

    override fun startDefaultInterfaceMonitor(listener: InterfaceUpdateListenerRef?) {
        stageLog("startDefaultInterfaceMonitor thread=${Thread.currentThread().name}")
        interfaceListener = listener
        startNetworkMonitor()
        // Immediate first report (official setListener does this):
        // the core blocks start until a default interface arrives.
        val connectivity = getSystemService(ConnectivityManager::class.java)
        val active = defaultNetwork ?: connectivity.activeNetwork
        stageLog("startDefaultInterfaceMonitor activeNetwork=$active")
        if (active != null) {
            reportDefaultInterface(active, "initial-active")
        } else {
            reportFallbackInterface("initial-no-active")
        }
    }

    override fun closeDefaultInterfaceMonitor(listener: InterfaceUpdateListenerRef?) {
        stageLog("closeDefaultInterfaceMonitor")
        // Keep the underlying monitor running (official keeps it
        // for LocalResolver); only detach the core listener.
        interfaceListener = null
        reportedNetwork = null
        try { listener?.close() } catch (_: Throwable) {}
    }

    private fun reportDefaultInterface(network: Network, source: String) {
        val listener = interfaceListener ?: run {
            stageLog("reportDefaultInterface($source,$network) skip: no listener")
            return
        }
        val connectivity = getSystemService(ConnectivityManager::class.java)
        val capabilities = connectivity.getNetworkCapabilities(network)
        if (capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true) {
            stageLog("reportDefaultInterface($source,$network) skip: VPN transport, fallback")
            reportFallbackInterface("$source-vpn")
            return
        }
        // Official retries: linkProperties/interfaceName can lag
        // onAvailable by a few hundred ms.
        var name: String? = null
        for (attempt in 0 until 10) {
            name = connectivity.getLinkProperties(network)?.interfaceName
            if (name != null) break
            try { Thread.sleep(100) } catch (_: InterruptedException) { break }
        }
        if (name == null) {
            stageLog("reportDefaultInterface($source,$network) skip: no interfaceName after retries, fallback")
            reportFallbackInterface("$source-no-ifname")
            return
        }
        val index = try {
            JavaNetworkInterface.getByName(name)?.index ?: 0
        } catch (_: Exception) {
            0
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            setUnderlyingNetworks(arrayOf(network))
        }
        defaultNetwork = network
        reportedNetwork = network
        stageLog("updateDefaultInterface $name index=$index source=$source")
        try {
            listener.updateDefaultInterface(name, index, false, false)
        } catch (e: Throwable) {
            stageLog("updateDefaultInterface failed: ${e.message}")
        }
    }

    /**
     * The core blocks start until a default interface is reported.
     * When the default network is unusable (VPN/stale/no name),
     * scan all networks for a non-VPN one with an interface name,
     * else fall back to a raw Java network interface.
     */
    private fun reportFallbackInterface(reason: String) {
        val listener = interfaceListener ?: run {
            stageLog("reportFallbackInterface($reason) skip: no listener")
            return
        }
        val connectivity = getSystemService(ConnectivityManager::class.java)
        val candidates = connectivity.allNetworks.mapNotNull { network ->
            val caps = connectivity.getNetworkCapabilities(network) ?: return@mapNotNull null
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return@mapNotNull null
            val name = connectivity.getLinkProperties(network)?.interfaceName
                ?: return@mapNotNull null
            val score = (if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) 2 else 0) +
                (if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) 1 else 0)
            Triple(network, name, score)
        }.sortedByDescending { it.third }
        stageLog(
            "reportFallbackInterface($reason) candidates=" +
                candidates.joinToString { "${it.second}@${it.first}" },
        )
        val best = candidates.firstOrNull()
        if (best != null) {
            // Avoid recursion: report directly.
            val (network, name, _) = best
            val caps = connectivity.getNetworkCapabilities(network)
            val index = try {
                JavaNetworkInterface.getByName(name)?.index ?: 0
            } catch (_: Exception) {
                0
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                setUnderlyingNetworks(arrayOf(network))
            }
            defaultNetwork = network
            reportedNetwork = network
            stageLog("updateDefaultInterface $name index=$index source=fallback-$reason")
            try {
                listener.updateDefaultInterface(name, index, false, false)
            } catch (e: Throwable) {
                stageLog("updateDefaultInterface(fallback) failed: ${e.message}")
            }
            return
        }
        // Last resort: raw interface enumeration (wlan0/rmnet*/...).
        val javaInterfaces = try {
            JavaNetworkInterface.getNetworkInterfaces()?.toList() ?: emptyList()
        } catch (_: Exception) {
            emptyList()
        }
        val raw = javaInterfaces
            .filter { iface ->
                try {
                    iface.isUp && !iface.isLoopback &&
                        iface.interfaceAddresses.isNotEmpty() &&
                        !iface.name.startsWith("tun") && !iface.name.startsWith("ppp")
                } catch (_: Exception) {
                    false
                }
            }
            .sortedBy { iface ->
                when {
                    iface.name.startsWith("wlan") -> 0
                    iface.name.startsWith("rmnet") || iface.name.startsWith("ccmni") -> 1
                    iface.name.startsWith("eth") -> 2
                    else -> 3
                }
            }
            .firstOrNull()
        if (raw != null) {
            stageLog(
                "updateDefaultInterface ${raw.name} index=${raw.index} " +
                    "source=raw-fallback-$reason",
            )
            try {
                listener.updateDefaultInterface(raw.name, raw.index, false, false)
            } catch (e: Throwable) {
                stageLog("updateDefaultInterface(raw) failed: ${e.message}")
            }
        } else {
            stageLog("reportFallbackInterface($reason): no usable interface found")
        }
    }

    override fun getInterfaces(): List<LibboxNetworkInterface> {
        stageLog("getInterfaces thread=${Thread.currentThread().name}")
        val connectivity = getSystemService(ConnectivityManager::class.java)
        val javaInterfaces = JavaNetworkInterface.getNetworkInterfaces()?.toList() ?: emptyList()
        val result = mutableListOf<LibboxNetworkInterface>()
        for (network in connectivity.allNetworks) {
            val linkProperties = connectivity.getLinkProperties(network) ?: continue
            val capabilities = connectivity.getNetworkCapabilities(network) ?: continue
            val name = linkProperties.interfaceName ?: continue
            val javaInterface = javaInterfaces.find { it.name == name } ?: continue
            val type = when {
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ->
                    InterfaceTypeWIFI
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ->
                    InterfaceTypeCellular
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ->
                    InterfaceTypeEthernet
                else -> InterfaceTypeOther
            }
            var flags = 0
            if (capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) {
                flags = flags or OsConstants.IFF_UP or OsConstants.IFF_RUNNING
            }
            if (javaInterface.isLoopback) flags = flags or OsConstants.IFF_LOOPBACK
            if (javaInterface.isPointToPoint) flags = flags or OsConstants.IFF_POINTOPOINT
            if (javaInterface.supportsMulticast()) flags = flags or OsConstants.IFF_MULTICAST
            // Strip IPv6 zone ids (%wlan0): core parses addresses
            // with netip.MustParsePrefix, which panics on zones.
            // Official client rebuilds Inet6Address from raw bytes.
            val addresses = javaInterface.interfaceAddresses.map {
                "${stripZone(it.address)}/${it.networkPrefixLength}"
            }
            val dnsServers = linkProperties.dnsServers.map { stripZone(it) }
            val gateways = linkProperties.routes
                .filter { it.destination.prefixLength == 0 }
                .mapNotNull { it.gateway }
                .filterNot { it.isAnyLocalAddress }
                .map { stripZone(it) }
            result.add(
                LibboxNetworkInterface(
                    index = javaInterface.index,
                    mtu = try {
                        javaInterface.mtu
                    } catch (_: Exception) {
                        0
                    },
                    name = name,
                    addresses = addresses,
                    flags = flags,
                    type = type,
                    dnsServer = dnsServers,
                    dnsSearchDomain = emptyList(),
                    gateway = gateways,
                    metered = !capabilities.hasCapability(
                        NetworkCapabilities.NET_CAPABILITY_NOT_METERED,
                    ),
                ),
            )
        }
        if (result.isEmpty()) {
            // Core may block on an empty interface list; enumerate
            // raw non-loopback interfaces as a fallback.
            for (javaInterface in javaInterfaces) {
                try {
                    if (!javaInterface.isUp || javaInterface.isLoopback) continue
                    if (javaInterface.name.startsWith("tun")) continue
                    val addresses = javaInterface.interfaceAddresses.map {
                        "${stripZone(it.address)}/${it.networkPrefixLength}"
                    }
                    if (addresses.isEmpty()) continue
                    result.add(
                        LibboxNetworkInterface(
                            index = javaInterface.index,
                            mtu = try { javaInterface.mtu } catch (_: Exception) { 0 },
                            name = javaInterface.name,
                            addresses = addresses,
                            flags = OsConstants.IFF_UP or OsConstants.IFF_RUNNING,
                            type = InterfaceTypeOther,
                            dnsServer = emptyList(),
                            dnsSearchDomain = emptyList(),
                            gateway = emptyList(),
                            metered = false,
                        ),
                    )
                } catch (_: Exception) {
                }
            }
            stageLog("getInterfaces fallback raw count=${result.size}")
        }
        stageLog("getInterfaces count=${result.size}")
        return result
    }

    override fun underNetworkExtension(): Boolean = false

    override fun underAppStore(): Boolean = false

    override fun includeAllNetworks(): Boolean = false

    override fun readWIFIState(): WIFIState {
        // wifi_ssid route rules need the real SSID. Android 10+
        // only reveals it with fine-location (or nearby-wifi on
        // 13+) permission granted and location services on;
        // otherwise SSID is "<unknown ssid>" and rules simply do
        // not match. The UI requests the permission when the user
        // configures a Wi-Fi condition / automation rule.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                val connectivity =
                    getSystemService(ConnectivityManager::class.java)
                val network = defaultNetwork ?: connectivity.activeNetwork
                val caps = network?.let {
                    connectivity.getNetworkCapabilities(it)
                }
                val wifiInfo = caps?.transportInfo as?
                    android.net.wifi.WifiInfo
                if (wifiInfo != null) {
                    var ssid = wifiInfo.ssid ?: ""
                    if (ssid.startsWith("\"") && ssid.endsWith("\"") &&
                        ssid.length >= 2
                    ) {
                        ssid = ssid.substring(1, ssid.length - 1)
                    }
                    if (ssid.isNotEmpty() && ssid != "<unknown ssid>") {
                        return WIFIState(ssid, wifiInfo.bssid ?: "")
                    }
                }
            } catch (e: Exception) {
                stageLog("readWIFIState transportInfo failed: ${e.message}")
            }
        }
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            ?: return WIFIState("", "")
        @Suppress("DEPRECATION")
        val info = wifi.connectionInfo ?: return WIFIState("", "")
        var ssid = info.ssid ?: ""
        if (ssid == "<unknown ssid>") return WIFIState("", "")
        if (ssid.startsWith("\"") && ssid.endsWith("\"") && ssid.length >= 2) {
            ssid = ssid.substring(1, ssid.length - 1)
        }
        return WIFIState(ssid, info.bssid ?: "")
    }

    override fun clearDNSCache() {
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

    override fun startNeighborMonitor(listener: NeighborUpdateListenerRef?) {
        // No-op instead of error: throwing here can fail router
        // Initialize if a neighbor rule is ever present.
        stageLog("startNeighborMonitor: not supported, ignoring")
    }

    override fun closeNeighborMonitor(listener: NeighborUpdateListenerRef?) {
        try { listener?.close() } catch (_: Throwable) {}
    }

    override fun registerMyInterface(name: String) {
    }

    override fun usePlatformShell(): Boolean = false

    override fun checkPlatformShell() {
        error("android: platform shell not supported")
    }

    override fun openShellSession(
        user: PlatformUser,
        command: String,
        environ: List<String>,
        term: String,
        rows: Int,
        cols: Int,
    ): ShellSession {
        error("android: platform shell not supported")
    }

    override fun lookupUser(username: String): PlatformUser {
        error("android: lookupUser not supported")
    }

    override fun lookupSFTPServer(): String {
        error("android: SFTP server not supported")
    }

    override fun readSystemSSHHostKey(): String {
        error("android: system SSH host key not supported")
    }

    override fun tailscaleHostname(): String = Build.MODEL ?: "SkyLane"

    override fun usePlatformBridge(): Boolean = false

    override fun createBridge(options: BridgeOptions): BridgeSession {
        error("android: platform bridge not supported")
    }

    override fun usePlatformAutoRedirect(): Boolean = false

    override fun createAutoRedirect(
        options: ByteArray,
        handler: AutoRedirectHandlerRef?,
    ): AutoRedirectSession {
        error("android: platform auto-redirect not supported")
    }

    private fun stripZone(address: InetAddress): String =
        address.hostAddress?.substringBefore('%') ?: ""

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

    // ---- CommandServerHandler（libbox 回调） ----

    override fun serviceStop() {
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

    override fun serviceReload() {
        KernelEvents.emitLog("info", "service reload requested by core")
    }

    override fun getSystemProxyStatus(): SystemProxyStatus =
        SystemProxyStatus(available = false, enabled = false)

    override fun setSystemProxyEnabled(enabled: Boolean) {
    }

    override fun triggerNativeCrash() {
        throw RuntimeException("debug native crash")
    }

    override fun writeDebugMessage(message: String) {
        Log.d(TAG, message)
        KernelEvents.emitLog("info", "[core] $message")
    }

    override fun connectSSHAgent(): Int = -1
}
