package com.bj1995112.skylane

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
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
import io.nekohasekai.libbox.BridgeOptions
import io.nekohasekai.libbox.BridgeSession
import io.nekohasekai.libbox.CommandClient
import io.nekohasekai.libbox.CommandClientHandler
import io.nekohasekai.libbox.CommandClientOptions
import io.nekohasekai.libbox.CommandServer
import io.nekohasekai.libbox.CommandServerHandler
import io.nekohasekai.libbox.ConnectionEvents
import io.nekohasekai.libbox.LogIterator
import io.nekohasekai.libbox.OutboundGroupIterator
import io.nekohasekai.libbox.OutboundGroupItemIterator
import io.nekohasekai.libbox.StatusMessage
import io.nekohasekai.libbox.ExchangeContext
import io.nekohasekai.libbox.Func
import io.nekohasekai.libbox.ConnectionOwner
import io.nekohasekai.libbox.InterfaceUpdateListener
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.libbox.LocalDNSTransport
import io.nekohasekai.libbox.NeighborUpdateListener
import io.nekohasekai.libbox.NetworkInterfaceIterator
import io.nekohasekai.libbox.OverrideOptions
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.libbox.PlatformUser
import io.nekohasekai.libbox.SetupOptions
import io.nekohasekai.libbox.ShellSession
import io.nekohasekai.libbox.StringIterator
import io.nekohasekai.libbox.SystemProxyStatus
import io.nekohasekai.libbox.TunOptions
import io.nekohasekai.libbox.WIFIState
import java.io.File
import java.net.InetAddress
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import org.json.JSONObject
import java.net.InetSocketAddress
import java.net.NetworkInterface as JavaNetworkInterface
import io.nekohasekai.libbox.NetworkInterface as LibboxNetworkInterface
import io.nekohasekai.libbox.Notification as LibboxNotification

/**
 * SkyLane 的 VPN 前台服务：持有 libbox CommandServer，并实现
 * PlatformInterface 把 Android 侧能力（TUN 建立、socket protect、
 * 默认接口监控、接口枚举）回调给 sing-box 内核。
 *
 * libbox API 已按 sing-box v1.14.11 的 gomobile 生成绑定逐项核对
 * （PlatformInterface 27 方法、TunOptions 迭代器、CommandServerHandler
 * 7 方法）；升级内核版本时须重新核对，见 docs/kernel-integration.md。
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
    }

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
                val config = intent.getStringExtra(EXTRA_CONFIG_JSON)
                profileName = intent.getStringExtra(EXTRA_PROFILE_NAME)
                if (config.isNullOrBlank()) {
                    setState("error", "missing config")
                    stopSelf()
                } else {
                    // Foreground promotion must happen promptly on
                    // the main thread; the blocking core start runs
                    // on coreExecutor.
                    if (startGuard.get()) {
                        stageLog("ACTION_START ignored: start already in progress")
                        return START_STICKY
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
                    coreExecutor.execute { startCore(config) }
                }
            }
            ACTION_STOP -> {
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

    override fun onRevoke() {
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
    private fun startCore(configJson: String) {
        if (!startGuard.compareAndSet(false, true)) {
            stageLog("startCore ignored: start already in progress")
            return
        }
        val generation = startGeneration.incrementAndGet()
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
                setState("error", "内核启动超时（25s），已中断")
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
        try {
            stageLog("startCore begin thread=${Thread.currentThread().name} configBytes=${configJson.length}")
            captureDefaultNetwork()
            // Official client starts its default-network monitor
            // BEFORE startOrReloadService, independent of the core
            // listener, so a default network is already known (and
            // LocalResolver can use it) when the core asks.
            startNetworkMonitor()
            ensureLibboxSetup()
            val server = commandServer ?: Libbox.newCommandServer(this, this).also {
                it.start()
                commandServer = it
            }
            connectLogClient()
            stageLog("commandServer ready, startOrReloadService")
            server.startOrReloadService(withCoreLogOutput(configJson), OverrideOptions())
            startedAtEpochMs = System.currentTimeMillis()
            stageLog("startOrReloadService returned")
            setState("running", "内核已启动")
        } catch (e: Throwable) {
            // Throwable, not just Exception: a linkage/native Error
            // must still reach the UI instead of leaving it in
            // "启动中" with no message.
            stageLog("startCore failed: ${e.javaClass.simpleName}: ${e.message}")
            emitCoreLogTail("start-failed")
            Log.e(TAG, "start core failed", e)
            setState("error", e.message ?: e.javaClass.simpleName)
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        } finally {
            startGuard.set(false)
            watchdog.shutdown()
        }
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
        val options = SetupOptions().apply {
            setBasePath(filesDir.absolutePath)
            setWorkingPath(working.absolutePath)
            setTempPath(temp.absolutePath)
            setFixAndroidStack(true)
            setLogMaxLines(3000)
            setCrashReportSource("SkyLane")
        }
        Libbox.setup(options)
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

        override fun exchange(ctx: ExchangeContext, message: ByteArray) {
            stageLog("localDNS exchange bytes=${message.size}")
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                ctx.errorCode(2)
                return
            }
            val network = defaultNetwork ?: run {
                captureDefaultNetwork()
                defaultNetwork
            }
            if (network == null) {
                ctx.errorCode(2)
                return
            }
            val signal = CancellationSignal()
            ctx.onCancel(object : Func {
                override fun invoke() { signal.cancel() }
            })
            DnsResolver.getInstance().rawQuery(
                network,
                message,
                DnsResolver.FLAG_NO_RETRY,
                { runnable -> Thread(runnable, "skylane-dns").start() },
                signal,
                object : DnsResolver.Callback<ByteArray> {
                    override fun onAnswer(answer: ByteArray, rcode: Int) {
                        if (rcode == 0) ctx.rawSuccess(answer) else ctx.errorCode(rcode)
                    }
                    override fun onError(error: DnsResolver.DnsException) {
                        val cause = error.cause
                        if (cause is ErrnoException) ctx.errnoCode(cause.errno)
                        else ctx.errorCode(2)
                    }
                },
            )
        }

        override fun lookup(ctx: ExchangeContext, network: String, domain: String) {
            stageLog("localDNS lookup $network $domain")
            val net = defaultNetwork ?: run {
                captureDefaultNetwork()
                defaultNetwork
            }
            if (net == null) {
                ctx.errorCode(2)
                return
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val signal = CancellationSignal()
                ctx.onCancel(object : Func {
                    override fun invoke() { signal.cancel() }
                })
                val callback = object : DnsResolver.Callback<Collection<InetAddress>> {
                    override fun onAnswer(answer: Collection<InetAddress>, rcode: Int) {
                        if (rcode == 0) {
                            val addresses = answer.mapNotNull { it.hostAddress }
                            if (addresses.isEmpty()) ctx.errorCode(3)
                            else ctx.success(addresses.joinToString("\n"))
                        } else {
                            ctx.errorCode(rcode)
                        }
                    }
                    override fun onError(error: DnsResolver.DnsException) {
                        val cause = error.cause
                        if (cause is ErrnoException) ctx.errnoCode(cause.errno)
                        else ctx.errorCode(2)
                    }
                }
                val executor = { runnable: Runnable ->
                    Thread(runnable, "skylane-dns").start()
                }
                when {
                    network.endsWith("4") -> DnsResolver.getInstance().query(
                        net, domain, DnsResolver.TYPE_A,
                        DnsResolver.FLAG_NO_RETRY, executor, signal, callback,
                    )
                    network.endsWith("6") -> DnsResolver.getInstance().query(
                        net, domain, DnsResolver.TYPE_AAAA,
                        DnsResolver.FLAG_NO_RETRY, executor, signal, callback,
                    )
                    else -> DnsResolver.getInstance().query(
                        net, domain,
                        DnsResolver.FLAG_NO_RETRY, executor, signal, callback,
                    )
                }
            } else {
                Thread({
                    try {
                        val addresses = net.getAllByName(domain)
                            .mapNotNull { it.hostAddress }
                        if (addresses.isEmpty()) ctx.errorCode(3)
                        else ctx.success(addresses.joinToString("\n"))
                    } catch (e: Exception) {
                        stageLog("localDNS lookup failed: ${e.message}")
                        ctx.errorCode(2)
                    }
                }, "skylane-dns").start()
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
            "openTun mtu=${options.getMTU()} autoRoute=${options.getAutoRoute()}",
        )
        if (prepare(this) != null) error("android: missing vpn permission")
        val builder = Builder()
            .setSession(profileName ?: "SkyLane")
            .setMtu(options.getMTU())
            // No setBlocking(false): official client leaves the
            // default blocking fd; sing-tun/gVisor reads assume it.

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            builder.setMetered(false)
        }

        val inet4 = options.getInet4Address()
        while (inet4.hasNext()) {
            val prefix = inet4.next()
            builder.addAddress(prefix.address(), prefix.prefix())
        }
        val inet6 = options.getInet6Address()
        while (inet6.hasNext()) {
            val prefix = inet6.next()
            builder.addAddress(prefix.address(), prefix.prefix())
        }

        if (options.getAutoRoute()) {
            if (options.getDNSMode()?.getValue() != Libbox.DNSModeDisabled) {
                val dns = options.getDNSServerAddress()
                while (dns.hasNext()) {
                    builder.addDnsServer(dns.next())
                }
            }
            // RouteRange 是内核预计算的路由范围，各 API 级别都可直接 addRoute，
            // 无需 API 33 的 excludeRoute。
            var hasRoute = false
            val routes4 = options.getInet4RouteRange()
            while (routes4.hasNext()) {
                val prefix = routes4.next()
                builder.addRoute(prefix.address(), prefix.prefix())
                hasRoute = true
            }
            val routes6 = options.getInet6RouteRange()
            while (routes6.hasNext()) {
                val prefix = routes6.next()
                builder.addRoute(prefix.address(), prefix.prefix())
                hasRoute = true
            }
            if (!hasRoute) {
                builder.addRoute("0.0.0.0", 0)
                builder.addRoute("::", 0)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val exclude4 = options.getInet4RouteExcludeAddress()
                while (exclude4.hasNext()) {
                    val prefix = exclude4.next()
                    try {
                        builder.excludeRoute(
                            IpPrefix(
                                java.net.InetAddress.getByName(prefix.address()),
                                prefix.prefix(),
                            ),
                        )
                    } catch (e: Exception) {
                        stageLog("excludeRoute4 failed: ${e.message}")
                    }
                }
                val exclude6 = options.getInet6RouteExcludeAddress()
                while (exclude6.hasNext()) {
                    val prefix = exclude6.next()
                    try {
                        builder.excludeRoute(
                            IpPrefix(
                                java.net.InetAddress.getByName(prefix.address()),
                                prefix.prefix(),
                            ),
                        )
                    } catch (e: Exception) {
                        stageLog("excludeRoute6 failed: ${e.message}")
                    }
                }
            }
            val include = options.getIncludePackage()
            while (include.hasNext()) {
                try {
                    builder.addAllowedApplication(include.next())
                } catch (e: PackageManager.NameNotFoundException) {
                    Log.w(TAG, "addAllowedApplication failed", e)
                }
            }
            val exclude = options.getExcludePackage()
            while (exclude.hasNext()) {
                try {
                    builder.addDisallowedApplication(exclude.next())
                } catch (e: PackageManager.NameNotFoundException) {
                    Log.w(TAG, "addDisallowedApplication failed", e)
                }
            }
            // 自身流量永不进 TUN（protect 之外的第二道防回环）。
            try {
                builder.addDisallowedApplication(packageName)
            } catch (_: Exception) {
            }
        }

        if (options.isHTTPProxyEnabled() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val bypass = mutableListOf<String>()
            val bypassIt = options.getHTTPProxyBypassDomain()
            while (bypassIt.hasNext()) bypass.add(bypassIt.next())
            builder.setHttpProxy(
                ProxyInfo.buildDirectProxy(
                    options.getHTTPProxyServer(),
                    options.getHTTPProxyServerPort(),
                    bypass,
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
        val packages = packageManager.getPackagesForUid(uid)?.toList() ?: emptyList()
        return ConnectionOwner().apply {
            setUserId(uid)
            setUserName(packages.firstOrNull() ?: "")
            setProcessPath("")
            setAndroidPackageNames(ListStringIterator(packages))
        }
    }

    // ---- 默认接口监控 ----

    private var interfaceListener: InterfaceUpdateListener? = null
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

    override fun startDefaultInterfaceMonitor(listener: InterfaceUpdateListener) {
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

    override fun closeDefaultInterfaceMonitor(listener: InterfaceUpdateListener) {
        stageLog("closeDefaultInterfaceMonitor")
        // Keep the underlying monitor running (official keeps it
        // for LocalResolver); only detach the core listener.
        interfaceListener = null
        reportedNetwork = null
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

    override fun getInterfaces(): NetworkInterfaceIterator {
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
                    Libbox.InterfaceTypeWIFI
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ->
                    Libbox.InterfaceTypeCellular
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ->
                    Libbox.InterfaceTypeEthernet
                else -> Libbox.InterfaceTypeOther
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
                LibboxNetworkInterface().apply {
                    setIndex(javaInterface.index)
                    setMTU(try {
                        javaInterface.mtu
                    } catch (_: Exception) {
                        0
                    })
                    setName(name)
                    setAddresses(ListStringIterator(addresses))
                    setFlags(flags)
                    setType(type)
                    setDNSServer(ListStringIterator(dnsServers))
                    setGateway(ListStringIterator(gateways))
                    setMetered(
                        !capabilities.hasCapability(
                            NetworkCapabilities.NET_CAPABILITY_NOT_METERED,
                        ),
                    )
                },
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
                        LibboxNetworkInterface().apply {
                            setIndex(javaInterface.index)
                            setMTU(try { javaInterface.mtu } catch (_: Exception) { 0 })
                            setName(javaInterface.name)
                            setAddresses(ListStringIterator(addresses))
                            setFlags(OsConstants.IFF_UP or OsConstants.IFF_RUNNING)
                            setType(Libbox.InterfaceTypeOther)
                            setDNSServer(ListStringIterator(emptyList()))
                            setGateway(ListStringIterator(emptyList()))
                            setMetered(false)
                        },
                    )
                } catch (_: Exception) {
                }
            }
            stageLog("getInterfaces fallback raw count=${result.size}")
        }
        stageLog("getInterfaces count=${result.size}")
        return ListNetworkInterfaceIterator(result)
    }

    override fun underNetworkExtension(): Boolean = false

    override fun underAppStore(): Boolean = false

    override fun includeAllNetworks(): Boolean = false

    override fun readWIFIState(): WIFIState {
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
            .setContentTitle(notification.getTitle())
            .setContentText(notification.getBody())
            .setSmallIcon(android.R.drawable.stat_sys_upload_done)
            .setAutoCancel(true)
            .build()
        manager.notify(notification.getIdentifier(), notification.getTypeID(), built)
    }

    override fun cancelNotification(identifier: String, typeID: Int) {
        getSystemService(NotificationManager::class.java).cancel(identifier, typeID)
    }

    override fun startNeighborMonitor(listener: NeighborUpdateListener) {
        // No-op instead of error: throwing here can fail router
        // Initialize if a neighbor rule is ever present.
        stageLog("startNeighborMonitor: not supported, ignoring")
    }

    override fun closeNeighborMonitor(listener: NeighborUpdateListener) {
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
        environ: StringIterator,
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

    private fun stripZone(address: InetAddress): String =
        address.hostAddress?.substringBefore('%') ?: ""

    /**
     * Force core logs to a file we can tail. CommandLog subscription
     * cannot deliver during box Initialize (GetDefaultLogLevel
     * returns ErrInvalid while instance==nil, killing the stream
     * before saved lines are sent), so a hang in Initialize leaves
     * no core log at all without this.
     */
    private fun withCoreLogOutput(configJson: String): String {
        return try {
            val root = JSONObject(configJson)
            val log = root.optJSONObject("log") ?: JSONObject()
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
            lines.takeLast(80).forEach { line ->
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

        override fun writeLogs(messageList: LogIterator) {
            while (messageList.hasNext()) {
                val entry = messageList.next()
                val level = when (entry.level) {
                    0, 1, 2 -> "error"
                    3 -> "warn"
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
                ),
            )
        }

        override fun writeGroups(message: OutboundGroupIterator) {
        }

        override fun writeOutbounds(message: OutboundGroupItemIterator) {
        }

        override fun initializeClashMode(modeList: StringIterator, currentMode: String) {
        }

        override fun updateClashMode(newMode: String) {
        }

        override fun writeConnectionEvents(events: ConnectionEvents) {
            // type: 0=new 1=update 2=closed (libbox ConnectionEvent*).
            // Dart aggregates hits/traffic per outbound+rule.
            val out = mutableListOf<Map<String, Any?>>()
            val iterator = events.iterator()
            while (iterator.hasNext()) {
                val event = iterator.next()
                val conn = event.connection
                out.add(
                    mapOf(
                        "type" to event.type,
                        "id" to event.id,
                        "uplinkDelta" to event.uplinkDelta,
                        "downlinkDelta" to event.downlinkDelta,
                        "outbound" to (conn?.outbound ?: ""),
                        "outboundType" to (conn?.outboundType ?: ""),
                        "rule" to (conn?.rule ?: ""),
                        "domain" to (conn?.domain ?: ""),
                        "destination" to (conn?.destination ?: ""),
                        "network" to (conn?.network ?: ""),
                    ),
                )
            }
            if (out.isNotEmpty() || events.reset) {
                KernelEvents.emitConnections(out)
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
            val options = CommandClientOptions().apply {
                addCommand(Libbox.CommandLog)
                // Traffic rates/totals + connection events for the
                // dashboard, insights and hit analysis. StatusInterval
                // left 0: daemon defaults to 1s ticks, and Uplink/
                // Downlink are bytes-per-interval (== B/s at 1s).
                addCommand(Libbox.CommandStatus)
                addCommand(Libbox.CommandConnections)
            }
            val client = Libbox.newCommandClient(logClientHandler, options)
            logClient = client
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
        stageLog("serviceStop callback from core")
        Thread({ stopCore() }, "skylane-stop").start()
    }

    override fun serviceReload() {
        KernelEvents.emitLog("info", "service reload requested by core")
    }

    override fun getSystemProxyStatus(): SystemProxyStatus = SystemProxyStatus().apply {
        setAvailable(false)
        setEnabled(false)
    }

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

    // ---- libbox 迭代器适配 ----

    private class ListStringIterator(private val items: List<String>) : StringIterator {
        private var index = 0
        override fun hasNext(): Boolean = index < items.size
        override fun len(): Int = items.size
        override fun next(): String = items[index++]
    }

    private class ListNetworkInterfaceIterator(
        private val items: List<LibboxNetworkInterface>,
    ) : NetworkInterfaceIterator {
        private var index = 0
        override fun hasNext(): Boolean = index < items.size
        override fun next(): LibboxNetworkInterface = items[index++]
    }
}
