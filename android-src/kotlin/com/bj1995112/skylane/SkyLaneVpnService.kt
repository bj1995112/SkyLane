package com.bj1995112.skylane

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.util.Log
import io.nekohasekai.libbox.CommandServer
import io.nekohasekai.libbox.CommandServerHandler
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.libbox.OverrideOptions
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.libbox.TunOptions
import java.io.File

/**
 * SkyLane 的 VPN 前台服务：持有 libbox CommandServer，并实现
 * PlatformInterface 把 Android 侧能力（TUN 建立、socket protect、
 * 日志）回调给 sing-box 内核。
 *
 * 注意：libbox 的确切 API 签名随版本变化，本文件按 sing-box
 * 1.13/1.14 形态手写；正式合并时须对着实际 libbox.aar 的
 * classes.jar 逐方法核对（见 docs/kernel-integration.md 第 4 节）。
 * 标 TODO(libbox-api) 处为已知需核对点。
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
    }

    private var commandServer: CommandServer? = null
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
                val config = intent.getStringExtra(EXTRA_CONFIG_JSON)
                profileName = intent.getStringExtra(EXTRA_PROFILE_NAME)
                if (config.isNullOrBlank()) {
                    KernelEvents.emitState("error", "missing config")
                    stopSelf()
                } else {
                    startCore(config)
                }
            }
            ACTION_STOP -> stopCore()
        }
        return START_STICKY
    }

    override fun onRevoke() {
        // 用户在系统设置里撤销 VPN 或其它 VPN 抢占时回调。
        stopCore()
        super.onRevoke()
    }

    override fun onDestroy() {
        stopCore()
        super.onDestroy()
    }

    private fun startCore(configJson: String) {
        setState("starting")
        startForeground(NOTIFICATION_ID, buildNotification())
        try {
            ensureLibboxSetup()
            val server = commandServer ?: CommandServer(this, this).also {
                commandServer = it
            }
            // TODO(libbox-api): 核对 startOrReloadService 签名与
            // OverrideOptions 字段（autoRedirect 等）。
            server.startOrReloadService(configJson, OverrideOptions())
            startedAtEpochMs = System.currentTimeMillis()
            setState("running")
        } catch (e: Exception) {
            Log.e(TAG, "start core failed", e)
            setState("error", e.message)
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
    }

    private fun stopCore() {
        if (state == "stopped") return
        setState("stopping")
        try {
            commandServer?.closeService()
        } catch (e: Exception) {
            Log.w(TAG, "closeService failed", e)
        }
        try {
            tunFd?.close()
        } catch (_: Exception) {
        }
        tunFd = null
        startedAtEpochMs = 0L
        setState("stopped")
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun ensureLibboxSetup() {
        // TODO(libbox-api): 核对 Libbox.setup 的 SetupOptions 字段
        // （basePath/workingPath/tempPath 等）与是否只需调用一次。
        val base = File(filesDir, "libbox").apply { mkdirs() }
        val options = io.nekohasekai.libbox.SetupOptions().apply {
            basePath = base.absolutePath
            workingPath = base.absolutePath
            tempPath = cacheDir.absolutePath
        }
        Libbox.setup(options)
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

    override fun usePlatformAutoDetectInterfaceControl(): Boolean = true

    override fun autoDetectInterfaceControl(fd: Int) {
        // 出站 socket 绕过 TUN，防止回环。
        if (!protect(fd)) {
            Log.w(TAG, "protect($fd) returned false")
        }
    }

    override fun openTun(options: TunOptions): Int {
        // TODO(libbox-api): 核对 TunOptions 的迭代器 API
        // （getInet4Address/getInet6Address/getDNSServerAddress/
        // getRouteAddress 等）与 include/exclude package 字段。
        val builder = Builder()
            .setSession(profileName ?: "SkyLane")
            .setMtu(options.mtu)
            .setBlocking(false)

        val inet4 = options.inet4Address
        while (inet4.hasNext()) {
            val prefix = inet4.next()
            builder.addAddress(prefix.address(), prefix.prefix())
        }
        val inet6 = options.inet6Address
        while (inet6.hasNext()) {
            val prefix = inet6.next()
            builder.addAddress(prefix.address(), prefix.prefix())
        }
        val dns = options.dnsServerAddress
        while (dns.hasNext()) {
            builder.addDnsServer(dns.next())
        }
        // 路由：libbox 给出 route address 列表时逐条添加；
        // 为空则走默认全路由（与配置中 tun inbound 的 route_address 对齐）。
        var hasRoute = false
        val routes = options.routeAddress
        while (routes.hasNext()) {
            val prefix = routes.next()
            builder.addRoute(prefix.address(), prefix.prefix())
            hasRoute = true
        }
        if (!hasRoute) {
            builder.addRoute("0.0.0.0", 0)
            builder.addRoute("::", 0)
        }
        // 分应用代理：include/exclude 包名列表（可能为空）。
        // TODO(libbox-api): 核对字段名与迭代方式；包名不存在时
        // addAllowedApplication 会抛 NameNotFoundException，需逐个容错。
        try {
            builder.addDisallowedApplication(packageName)
        } catch (_: Exception) {
        }

        val fd = builder.establish()
            ?: throw IllegalStateException("VpnService.Builder.establish() returned null")
        tunFd?.close()
        tunFd = fd
        return fd.fd
    }

    override fun writeLog(message: String) {
        KernelEvents.emitLog("info", message)
    }

    override fun useProcFS(): Boolean = false

    // 以下为进程/包名查询类回调：MVP 返回不支持，sing-box 会降级。
    // TODO(libbox-api): 核对方法集（findConnectionOwner /
    // packageNameByUid / uidByPackageName / readWIFIState /
    // localDNSTransport / systemCertificates 等随版本增减）。

    override fun findConnectionOwner(
        ipProtocol: Int,
        sourceAddress: String,
        sourcePort: Int,
        destinationAddress: String,
        destinationPort: Int,
    ): Int = -1

    override fun packageNameByUid(uid: Int): String = ""

    override fun uidByPackageName(packageName: String): Int = -1

    // ---- CommandServerHandler（libbox 回调） ----

    // TODO(libbox-api): 核对 handler 方法集（serviceStop /
    // serviceReload / getSystemProxyStatus / setSystemProxyEnabled 等）。
    override fun serviceStop() {
        stopCore()
    }

    override fun serviceReload() {
        // 配置热重载由 start 通道再次调用 startOrReloadService 完成，
        // 这里仅记录日志。
        KernelEvents.emitLog("info", "service reload requested by core")
    }
}
