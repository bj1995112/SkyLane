package com.skylane.app

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.BatteryManager
import android.content.pm.ApplicationInfo
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.util.Base64
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import android.net.VpnService
import android.os.Build
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/** 内核状态的进程内快照，供 getStatus 同步读取。 */
object KernelState {
    @Volatile var state: String = "stopped"
    @Volatile var profileName: String? = null
    // Notification / QS-tile labels (出口 / 模式), set on start.
    @Volatile var exitName: String? = null
    @Volatile var modeLabel: String? = null
    @Volatile var startedAtEpochMs: Long = 0L
    // Latest CommandStatus sample, written by the VPN service's
    // CommandClient subscription; read by getTrafficStats.
    @Volatile var uplinkBytes: Long = 0L
    @Volatile var downlinkBytes: Long = 0L
    @Volatile var uplinkBps: Long = 0L
    @Volatile var downlinkBps: Long = 0L
    @Volatile var connectionsIn: Int = 0
    @Volatile var connectionsOut: Int = 0
    // Process CPU share of all cores in percent (0..100), sampled
    // by CpuSampler; -1 until two samples exist to diff.
    @Volatile var cpuPercent: Double = -1.0
}

/**
 * Real process CPU usage from /proc/self/stat jiffies
 * (utime + stime; libbox runs in this process, so this includes
 * the kernel). Each [sample] diffs against the previous call and
 * returns the share of total CPU capacity (all cores) over that
 * interval, or -1 when no interval exists yet / /proc is
 * unreadable. Callers: the 1 s CommandStatus handler while the
 * kernel runs, and getTrafficStats polls from the system drawer.
 */
object CpuSampler {
    private var lastJiffies: Long = -1L
    private var lastNanos: Long = 0L

    private val clockTicksPerSecond: Long by lazy {
        try {
            android.system.Os.sysconf(android.system.OsConstants._SC_CLK_TCK)
                .takeIf { it > 0 } ?: 100L
        } catch (_: Throwable) {
            100L
        }
    }

    private fun processJiffies(): Long? = try {
        val stat = java.io.File("/proc/self/stat").readText()
        // comm (field 2) may contain spaces/parens; fields after the
        // last ')' start at state (field 3), so utime (14) and
        // stime (15) are indices 11 and 12 of the remainder.
        val fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ')
        fields[11].toLong() + fields[12].toLong()
    } catch (_: Throwable) {
        null
    }

    @Synchronized
    fun sample(): Double {
        val jiffies = processJiffies() ?: return KernelState.cpuPercent
        val now = android.os.SystemClock.elapsedRealtimeNanos()
        val prevJiffies = lastJiffies
        val prevNanos = lastNanos
        if (prevJiffies < 0 || now <= prevNanos) {
            lastJiffies = jiffies
            lastNanos = now
            return KernelState.cpuPercent
        }
        val elapsedSec = (now - prevNanos) / 1_000_000_000.0
        // Too-short intervals quantize to 0/100 noise; keep the
        // baseline so the next call diffs over a longer window.
        if (elapsedSec < 0.2) return KernelState.cpuPercent
        lastJiffies = jiffies
        lastNanos = now
        val cores = Runtime.getRuntime().availableProcessors().coerceAtLeast(1)
        val percent = (jiffies - prevJiffies).coerceAtLeast(0L) * 100.0 /
            (elapsedSec * clockTicksPerSecond * cores)
        KernelState.cpuPercent = percent.coerceIn(0.0, 100.0)
        return KernelState.cpuPercent
    }
}

/** Kotlin → Dart 事件推送（state / traffic / log）。 */
object KernelEvents {
    private var sink: EventChannel.EventSink? = null
    private val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())

    fun attach(sink: EventChannel.EventSink?) {
        this.sink = sink
    }

    private fun emit(event: Map<String, Any?>) {
        val current = sink ?: return
        mainHandler.post { current.success(event) }
    }

    fun emitState(state: String, message: String? = null) {
        emit(mapOf("type" to "state", "state" to state, "message" to message))
    }

    // Core log lines carry ANSI color escapes ([36mINFO[0m ...);
    // strip them centrally so no UI surface shows raw codes.
    private val ansiPattern = Regex("\u001B\\[[0-9;]*m|\\[[0-9;]+m")

    fun stripAnsi(message: String): String = ansiPattern.replace(message, "")

    fun emitLog(level: String, message: String) {
        emit(
            mapOf(
                "type" to "log",
                "level" to level,
                "message" to stripAnsi(message),
                "epochMs" to System.currentTimeMillis(),
            ),
        )
    }

    fun emitConnections(events: List<Map<String, Any?>>) {
        emit(mapOf("type" to "connections", "events" to events))
    }

    fun emitTraffic(stats: Map<String, Any?>) {
        emit(stats + ("type" to "traffic"))
    }

    /** Outbound groups with per-node urltest delays (CommandGroup). */
    fun emitGroups(groups: List<Map<String, Any?>>) {
        emit(mapOf("type" to "groups", "groups" to groups))
    }
}

/**
 * Actions the VPN service (kernel build) registers for the channel
 * to invoke; null in no-kernel builds / while stopped, in which
 * case the channel reports false instead of pretending.
 */
object KernelActions {
    /** Trigger a urltest sweep of one group tag; true if accepted. */
    @Volatile var urlTestGroup: ((String) -> Boolean)? = null

    /**
     * Live-switch a selector group to a member tag via libbox
     * selectOutbound; true only when the kernel accepted it.
     */
    @Volatile var selectOutbound: ((String, String) -> Boolean)? = null
}

/**
 * Flutter ↔ Kotlin 通道注册。接口约定见 docs/kernel-integration.md 第 3 节。
 * 在 MainActivity.configureFlutterEngine 中调用 [register]。
 */
object KernelChannel {
    // Live switches and urltest triggers run off the main
    // thread (the libbox calls are blocking RPCs) and strictly
    // in request order, so rapid manual switches cannot land
    // out of order and a slow urlTest cannot stall the UI.
    private val rpcExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "skylane-rpc").apply { isDaemon = true }
    }
    private val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())

    private const val METHOD_CHANNEL = "com.skylane.app/kernel"
    private const val EVENT_CHANNEL = "com.skylane.app/kernel_events"
    const val VPN_REQUEST_CODE = 1002

    /**
     * App-shortcut deep link (`skylane_launch_action` extra,
     * e.g. "insights" / "tools") stashed by MainActivity on
     * cold start / onNewIntent; Dart consumes it once via the
     * "consumeLaunchAction" method call, which clears it.
     */
    @Volatile var pendingLaunchAction: String? = null

    /**
     * prepareVpn 调用方在系统授权页返回前一直挂起等待，不先回
     * false。授权允许后 Dart 侧的 connect() 自动继续启动，用户
     * 只需点一次连接（与官方客户端一致）。并发调用（例如取消后
     * 立刻重连、旧调用还没返回）共用同一次系统授权，全部在
     * onActivityResult 时一并回复。
     */
    private val pendingVpnResults = mutableListOf<MethodChannel.Result>()

    /** MainActivity.onActivityResult 转发到这里。 */
    fun onVpnPermissionResult(activity: Activity, requestCode: Int, resultCode: Int) {
        if (requestCode != VPN_REQUEST_CODE) return
        val granted = resultCode == Activity.RESULT_OK &&
            VpnService.prepare(activity) == null
        val pending = pendingVpnResults.toList()
        pendingVpnResults.clear()
        pending.forEach { it.success(granted) }
    }

    fun register(activity: Activity, engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "prepareVpn" -> {
                        val intent = VpnService.prepare(activity)
                        when {
                            intent == null -> result.success(true)
                            pendingVpnResults.isNotEmpty() -> {
                                // 系统授权页已在前台，等同一次结果。
                                pendingVpnResults.add(result)
                            }
                            else -> {
                                pendingVpnResults.add(result)
                                try {
                                    activity.startActivityForResult(
                                        intent,
                                        VPN_REQUEST_CODE,
                                    )
                                } catch (e: Exception) {
                                    pendingVpnResults.remove(result)
                                    result.error(
                                        "vpn_permission_failed",
                                        e.message,
                                        null,
                                    )
                                }
                            }
                        }
                    }
                    "start" -> {
                        val config = call.argument<String>("configJson")
                        if (!KernelBackend.available) {
                            // 无内核包（libbox.aar 缺失时编译）：明确错误态，
                            // 不假装连接成功。与 Dart 侧约定 code=core_unavailable。
                            KernelEvents.emitState("error", "core_unavailable")
                            result.error(
                                "core_unavailable",
                                "sing-box core (libbox) is not bundled in this build",
                                null,
                            )
                        } else if (config.isNullOrBlank()) {
                            result.error("invalid_config", "configJson is empty", null)
                        } else if (VpnService.prepare(activity) != null) {
                            result.error(
                                "vpn_permission_denied",
                                "VPN permission not granted; call prepareVpn first",
                                null,
                            )
                        } else {
                            // 配置经文件传递，Intent 只带 token：
                            // 大配置放 Intent extra 会撞 Binder
                            // ~1MB 事务上限（TransactionTooLarge）。
                            val token =
                                BootState.savePendingStartConfig(activity, config)
                            if (token == null) {
                                KernelState.state = "error"
                                KernelEvents.emitState(
                                    "error",
                                    "配置写入失败，无法启动内核",
                                )
                                result.error(
                                    "start_failed",
                                    "failed to persist pending config",
                                    null,
                                )
                            } else {
                                val intent =
                                    Intent(activity, SkyLaneVpnService::class.java)
                                        .setAction(SkyLaneVpnService.ACTION_START)
                                        .putExtra(
                                            SkyLaneVpnService.EXTRA_CONFIG_TOKEN,
                                            token,
                                        )
                                        .putExtra(
                                            SkyLaneVpnService.EXTRA_PROFILE_NAME,
                                            call.argument<String>("profileName"),
                                        )
                                        .putExtra(
                                            SkyLaneVpnService.EXTRA_EXIT_NAME,
                                            call.argument<String>("exitName"),
                                        )
                                        .putExtra(
                                            SkyLaneVpnService.EXTRA_MODE_LABEL,
                                            call.argument<String>("modeLabel"),
                                        )
                                // 保存为候选配置：内核真跑起来后才晋升
                                // last-known-good（开机自连/回滚用），
                                // 启动失败不覆盖上次可用配置。
                                BootState.saveCandidateConfig(
                                    activity,
                                    config,
                                    call.argument<String>("profileName"),
                                    call.argument<String>("exitName"),
                                    call.argument<String>("modeLabel"),
                                )
                                KernelState.state = "starting"
                                KernelEvents.emitState("starting", "正在启动内核…")
                                // startForegroundService 为 API 26+，minSdk 24 需守卫。
                                try {
                                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                        activity.startForegroundService(intent)
                                    } else {
                                        activity.startService(intent)
                                    }
                                    result.success(true)
                                } catch (e: Exception) {
                                    // 服务没拉起来，pending 文件别留着
                                    // 被下次启动误读（token 一次性，
                                    // 这里直接消费掉）。
                                    BootState.consumePendingStartConfig(
                                        activity,
                                        token,
                                    )
                                    KernelState.state = "error"
                                    KernelEvents.emitState("error", e.message)
                                    result.error("start_failed", e.message, null)
                                }
                            }
                        }
                    }
                    "updateNotificationLabels" -> {
                        // Only a running/starting service has a
                        // notification to refresh; never start the
                        // service just to rename labels.
                        if (KernelState.state == "running" ||
                            KernelState.state == "starting"
                        ) {
                            val intent = Intent(
                                activity,
                                SkyLaneVpnService::class.java,
                            ).setAction(SkyLaneVpnService.ACTION_UPDATE_LABELS)
                                .putExtra(
                                    SkyLaneVpnService.EXTRA_PROFILE_NAME,
                                    call.argument<String>("profileName"),
                                )
                                .putExtra(
                                    SkyLaneVpnService.EXTRA_EXIT_NAME,
                                    call.argument<String>("exitName"),
                                )
                                .putExtra(
                                    SkyLaneVpnService.EXTRA_MODE_LABEL,
                                    call.argument<String>("modeLabel"),
                                )
                            try {
                                activity.startService(intent)
                            } catch (_: Exception) {
                                // Background-start restriction: the
                                // next start/reload carries labels.
                            }
                        }
                        result.success(null)
                    }
                    "stop" -> {
                        // 显式停止后开机不再自动恢复。
                        BootState.markStopped(activity)
                        if (KernelState.state != "stopped") {
                            val intent = Intent(activity, SkyLaneVpnService::class.java)
                                .setAction(SkyLaneVpnService.ACTION_STOP)
                            activity.startService(intent)
                        }
                        result.success(true)
                    }
                    "consumeLaunchAction" -> {
                        val action = pendingLaunchAction
                        pendingLaunchAction = null
                        result.success(action)
                    }
                    "savedLocalProxyPassword" -> result.success(
                        BootState.savedLocalProxyPassword(activity),
                    )
                    "savedLocalProxyCredentials" -> result.success(
                        BootState.savedLocalProxyCredentials(activity),
                    )
                    "getStatus" -> result.success(
                        mapOf(
                            "state" to KernelState.state,
                            "sinceEpochMs" to KernelState.startedAtEpochMs,
                            "coreVersion" to coreVersion(),
                            "profileName" to KernelState.profileName,
                        ),
                    )
                    "getCoreVersion" -> result.success(coreVersion())
                    "getTrafficStats" -> result.success(trafficStats())
                    "listInstalledApps" -> listInstalledApps(activity, result)
                    "pickTextFile" -> pickTextFile(activity, result)
                    "saveTextFile" -> saveTextFile(activity, call, result)
                    "getDeviceState" -> result.success(deviceState(activity))
                    "requestLocationPermission" ->
                        requestLocationPermission(activity, result)
                    "requestNotificationPermission" ->
                        requestNotificationPermission(activity, result)
                    "urlTestGroup" -> {
                        val tag = call.argument<String>("groupTag")
                        val handler = KernelActions.urlTestGroup
                        if (tag == null || handler == null) {
                            result.success(false)
                        } else {
                            rpcExecutor.execute {
                                val ok = try {
                                    handler(tag)
                                } catch (e: Exception) {
                                    false
                                }
                                mainHandler.post { result.success(ok) }
                            }
                        }
                    }
                    "selectOutbound" -> {
                        val groupTag = call.argument<String>("groupTag")
                        val outboundTag = call.argument<String>("outboundTag")
                        val handler = KernelActions.selectOutbound
                        if (groupTag == null || outboundTag == null ||
                            handler == null
                        ) {
                            result.success(false)
                        } else {
                            rpcExecutor.execute {
                                val ok = try {
                                    handler(groupTag, outboundTag)
                                } catch (e: Exception) {
                                    false
                                }
                                mainHandler.post { result.success(ok) }
                            }
                        }
                    }
                    "syncPlatformSettings" -> {
                        BootState.syncSettings(
                            activity,
                            call.argument<Boolean>("autoConnectOnBoot") ?: false,
                            call.argument<Boolean>("killSwitchEnabled") ?: true,
                        )
                        result.success(null)
                    }
                    "alwaysOnVpnState" -> {
                        // Settings.Secure keys the system VPN settings
                        // write: always_on_vpn_app = package name,
                        // always_on_vpn_lockdown = 1 when "block
                        // connections without VPN" is on.
                        val resolver = activity.contentResolver
                        val app = try {
                            android.provider.Settings.Secure.getString(
                                resolver, "always_on_vpn_app",
                            )
                        } catch (e: Exception) {
                            null
                        }
                        val lockdown = try {
                            android.provider.Settings.Secure.getInt(
                                resolver, "always_on_vpn_lockdown", 0,
                            ) == 1
                        } catch (e: Exception) {
                            false
                        }
                        result.success(
                            mapOf(
                                "alwaysOn" to (app == activity.packageName),
                                "lockdown" to lockdown,
                            ),
                        )
                    }
                    "openVpnSettings" -> {
                        try {
                            activity.startActivity(
                                Intent(
                                    android.provider.Settings.ACTION_VPN_SETTINGS,
                                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                            )
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "installApk" -> installApk(activity, call, result)
                    else -> result.notImplemented()
                }
            }

        EventChannel(engine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    KernelEvents.attach(events)
                }

                override fun onCancel(arguments: Any?) {
                    KernelEvents.attach(null)
                }
            })
    }

    /**
     * 把下载好的更新 APK 交给系统安装器（FileProvider content://）。
     * 未授予「安装未知应用」时打开系统设置页并回 "permission"，
     * Dart 侧提示用户授权后重试；成功拉起安装器回 "installing"。
     */
    private fun installApk(
        activity: Activity,
        call: io.flutter.plugin.common.MethodCall,
        result: MethodChannel.Result,
    ) {
        val path = call.argument<String>("path")
        if (path.isNullOrBlank()) {
            result.error("invalid_path", "path is empty", null)
            return
        }
        val file = java.io.File(path)
        if (!file.exists()) {
            result.error("apk_not_found", "APK 文件不存在：$path", null)
            return
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                !activity.packageManager.canRequestPackageInstalls()
            ) {
                val settingsIntent = Intent(
                    android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    android.net.Uri.parse("package:" + activity.packageName),
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                activity.startActivity(settingsIntent)
                result.success("permission")
                return
            }
            val uri = androidx.core.content.FileProvider.getUriForFile(
                activity,
                activity.packageName + ".fileprovider",
                file,
            )
            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(installIntent)
            result.success("installing")
        } catch (e: Exception) {
            result.error("install_failed", e.message, null)
        }
    }

    private fun coreVersion(): String = KernelBackend.coreVersion()

    /**
     * 已安装应用列表，供流分类「安卓应用」条件选择包名。
     * 需要 Manifest 的 QUERY_ALL_PACKAGES（侧载分发用途）。
     * PackageManager 查询与图标渲染放后台线程，结果回主线程回复。
     */
    private val appListExecutor = Executors.newSingleThreadExecutor()

    private fun listInstalledApps(activity: Activity, result: MethodChannel.Result) {
        val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
        appListExecutor.execute {
            try {
                val pm = activity.packageManager
                val apps = pm.getInstalledApplications(0)
                    .filter { it.packageName != activity.packageName }
                    .map { info ->
                        mapOf<String, Any?>(
                            "name" to pm.getApplicationLabel(info).toString(),
                            "packageName" to info.packageName,
                            "isSystem" to (
                                info.flags and ApplicationInfo.FLAG_SYSTEM != 0 ||
                                    info.flags and
                                        ApplicationInfo.FLAG_UPDATED_SYSTEM_APP != 0
                                ),
                            "iconBase64" to iconBase64(pm.getApplicationIcon(info)),
                        )
                    }
                    .sortedBy { (it["name"] as String).lowercase() }
                mainHandler.post { result.success(apps) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("list_apps_failed", e.message, null)
                }
            }
        }
    }

    /** 图标渲染为 48px PNG 的 base64；失败返回 null，Dart 侧用首字母占位。 */
    private fun iconBase64(drawable: Drawable): String? {
        return try {
            val size = 48
            val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            drawable.setBounds(0, 0, size, size)
            drawable.draw(canvas)
            val out = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            bitmap.recycle()
            Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
        } catch (e: Exception) {
            null
        }
    }

    private fun trafficStats(): Map<String, Any?> = mapOf(
        "uplinkBytes" to KernelState.uplinkBytes,
        "downlinkBytes" to KernelState.downlinkBytes,
        "uplinkBps" to KernelState.uplinkBps,
        "downlinkBps" to KernelState.downlinkBps,
        "connectionsIn" to KernelState.connectionsIn,
        "connectionsOut" to KernelState.connectionsOut,
        // Sampled on poll so the system drawer shows live CPU even
        // while the kernel (and its 1 s status stream) is stopped.
        "cpuPercent" to CpuSampler.sample(),
    )

    // ---- SAF 本地文件选择 ----
    // Manual path entry cannot read shared storage under scoped
    // storage; ACTION_OPEN_DOCUMENT grants per-file access instead.
    private val pendingPickResults = mutableListOf<MethodChannel.Result>()
    const val PICK_FILE_REQUEST_CODE = 1003

    private fun pickTextFile(activity: Activity, result: MethodChannel.Result) {
        if (pendingPickResults.isNotEmpty()) {
            pendingPickResults.add(result)
            return
        }
        pendingPickResults.add(result)
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
            }
            activity.startActivityForResult(intent, PICK_FILE_REQUEST_CODE)
        } catch (e: Exception) {
            pendingPickResults.remove(result)
            result.error("pick_file_failed", e.message, null)
        }
    }

    /** MainActivity.onActivityResult 转发到这里。 */
    fun onPickFileResult(
        activity: Activity,
        requestCode: Int,
        resultCode: Int,
        data: Intent?,
    ) {
        if (requestCode != PICK_FILE_REQUEST_CODE) return
        val pending = pendingPickResults.toList()
        pendingPickResults.clear()
        val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
        if (uri == null) {
            pending.forEach { it.success(null) }
            return
        }
        appListExecutor.execute {
            val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
            try {
                val name = queryDisplayName(activity, uri)
                val bytes = activity.contentResolver.openInputStream(uri)
                    ?.use { it.readBytes() }
                    ?: throw IllegalStateException("无法打开所选文件")
                // 与 Dart 侧 parseBackupJson / localBackupMaxBytes
                // 一致：本机导出的备份文件必须能再导回来。
                if (bytes.size > 64 * 1024 * 1024) {
                    throw IllegalStateException("文件过大（超过 64 MB）")
                }
                // 严格 UTF-8 解码：默认 String(bytes, UTF_8) 会把
                // 损坏字节静默替换成 �，备份 JSON 可能带着被改掉
                // 的订阅链接/凭据蒙混过关。解不出来就明确报错，
                // 让用户换文件，而不是恢复一份悄悄变了样的数据。
                val content = try {
                    Charsets.UTF_8.newDecoder()
                        .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                        .onUnmappableCharacter(
                            java.nio.charset.CodingErrorAction.REPORT,
                        )
                        .decode(java.nio.ByteBuffer.wrap(bytes))
                        .toString()
                } catch (e: java.nio.charset.CharacterCodingException) {
                    throw IllegalStateException(
                        "文件不是有效的 UTF-8 文本，可能已损坏或不是备份文件",
                    )
                }
                mainHandler.post {
                    pending.forEach {
                        it.success(mapOf("name" to name, "content" to content))
                    }
                }
            } catch (e: Exception) {
                mainHandler.post {
                    pending.forEach {
                        it.error("read_file_failed", e.message, null)
                    }
                }
            }
        }
    }

    // ---- SAF 本地文件保存（本地备份导出） ----
    // ACTION_CREATE_DOCUMENT 让用户选位置/文件名，写入经
    // contentResolver 完成；写应用私有目录用户在文件管理器里
    // 拿不到，不算真导出。取消返回 null，失败 result.error。
    private data class PendingSave(
        val result: MethodChannel.Result,
        val content: String,
    )

    private val pendingSaveResults = mutableListOf<PendingSave>()
    const val SAVE_FILE_REQUEST_CODE = 1004

    private fun saveTextFile(
        activity: Activity,
        call: io.flutter.plugin.common.MethodCall,
        result: MethodChannel.Result,
    ) {
        val name = call.argument<String>("name")?.takeIf { it.isNotBlank() }
            ?: "skylane-backup.json"
        val content = call.argument<String>("content") ?: ""
        val mimeType = call.argument<String>("mimeType")
            ?.takeIf { it.isNotBlank() } ?: "application/json"
        if (pendingSaveResults.isNotEmpty()) {
            pendingSaveResults.add(PendingSave(result, content))
            return
        }
        pendingSaveResults.add(PendingSave(result, content))
        try {
            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = mimeType
                putExtra(Intent.EXTRA_TITLE, name)
            }
            activity.startActivityForResult(intent, SAVE_FILE_REQUEST_CODE)
        } catch (e: Exception) {
            pendingSaveResults.clear()
            result.error("save_file_failed", e.message, null)
        }
    }

    /** MainActivity.onActivityResult 转发到这里。 */
    fun onSaveFileResult(
        activity: Activity,
        requestCode: Int,
        resultCode: Int,
        data: Intent?,
    ) {
        if (requestCode != SAVE_FILE_REQUEST_CODE) return
        val pending = pendingSaveResults.toList()
        pendingSaveResults.clear()
        val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
        if (uri == null) {
            pending.forEach { it.result.success(null) }
            return
        }
        appListExecutor.execute {
            val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
            try {
                val name = queryDisplayName(activity, uri)
                // 每个挂起调用写各自的内容（正常只有一个）。
                for (save in pending) {
                    val out = activity.contentResolver
                        .openOutputStream(uri, "wt")
                        ?: throw IllegalStateException("无法打开所选文件")
                    out.use { it.write(save.content.toByteArray(Charsets.UTF_8)) }
                }
                mainHandler.post {
                    pending.forEach { it.result.success(name) }
                }
            } catch (e: Exception) {
                mainHandler.post {
                    pending.forEach {
                        it.result.error("write_file_failed", e.message, null)
                    }
                }
            }
        }
    }

    private fun queryDisplayName(activity: Activity, uri: android.net.Uri): String {
        try {
            activity.contentResolver.query(
                uri,
                arrayOf(android.provider.OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(
                        android.provider.OpenableColumns.DISPLAY_NAME,
                    )
                    if (index >= 0) cursor.getString(index)?.let { return it }
                }
            }
        } catch (_: Exception) {
        }
        return uri.lastPathSegment ?: "本地文件"
    }

    // ---- 自动化信号：Wi-Fi SSID / 充电状态 ----

    /**
     * 当前设备信号，供 Dart 侧自动化引擎匹配规则。
     * SSID 在 Android 10+ 需要精确定位权限才可见，否则系统返回
     * "<unknown ssid>"，这里统一回 null，UI 明确提示授权。
     * 充电状态读粘性电池广播，无需权限。
     */
    private fun deviceState(activity: Activity): Map<String, Any?> {
        var wifiConnected = false
        var ssid: String? = null
        try {
            val cm = activity.getSystemService(Context.CONNECTIVITY_SERVICE)
                as ConnectivityManager
            val caps = cm.activeNetwork?.let { cm.getNetworkCapabilities(it) }
            wifiConnected =
                caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
            if (wifiConnected) {
                val wifi = activity.applicationContext
                    .getSystemService(Context.WIFI_SERVICE) as WifiManager
                @Suppress("DEPRECATION")
                val raw = wifi.connectionInfo?.ssid?.trim('"')
                if (!raw.isNullOrEmpty() && raw != "<unknown ssid>") {
                    ssid = raw
                }
            }
        } catch (_: Exception) {
            // 信号读不到就回未知，时间类规则不受影响。
        }
        var charging = false
        var batteryLevel: Int? = null
        try {
            val battery = activity.registerReceiver(
                null,
                IntentFilter(Intent.ACTION_BATTERY_CHANGED),
            )
            val status = battery?.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
            charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                status == BatteryManager.BATTERY_STATUS_FULL
            val level = battery?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
            val scale = battery?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
            if (level >= 0 && scale > 0) batteryLevel = level * 100 / scale
        } catch (_: Exception) {
        }
        return mapOf(
            "ssid" to ssid,
            "wifiConnected" to wifiConnected,
            "charging" to charging,
            "batteryLevel" to batteryLevel,
        )
    }

    private val pendingLocationResults = mutableListOf<MethodChannel.Result>()
    const val LOCATION_REQUEST_CODE = 1004

    /**
     * 请求精确定位权限（仅用于读取当前 Wi-Fi 名称匹配自动化规则，
     * 不采集位置）。已授权直接回 true；否则挂起等
     * onRequestPermissionsResult。
     */
    private fun requestLocationPermission(
        activity: Activity,
        result: MethodChannel.Result,
    ) {
        val granted = activity.checkSelfPermission(
            Manifest.permission.ACCESS_FINE_LOCATION,
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) {
            result.success(true)
            return
        }
        pendingLocationResults.add(result)
        try {
            activity.requestPermissions(
                arrayOf(Manifest.permission.ACCESS_FINE_LOCATION),
                LOCATION_REQUEST_CODE,
            )
        } catch (e: Exception) {
            pendingLocationResults.remove(result)
            result.error("location_permission_failed", e.message, null)
        }
    }

    /** MainActivity.onRequestPermissionsResult 转发到这里。 */
    fun onLocationPermissionResult(requestCode: Int, grantResults: IntArray) {
        if (requestCode != LOCATION_REQUEST_CODE) return
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        val pending = pendingLocationResults.toList()
        pendingLocationResults.clear()
        pending.forEach { it.success(granted) }
    }

    private val pendingNotificationResults = mutableListOf<MethodChannel.Result>()
    const val NOTIFICATION_REQUEST_CODE = 1005

    /**
     * Android 13+ (API 33) POST_NOTIFICATIONS 运行时权限：连接前
     * 由 Dart 侧首次调用。低于 33 或已授权直接回 true；否则挂起
     * 等 onRequestPermissionsResult。拒绝不阻断连接（前台服务
     * 仍运行，只是通知不显示）。
     */
    private fun requestNotificationPermission(
        activity: Activity,
        result: MethodChannel.Result,
    ) {
        if (Build.VERSION.SDK_INT < 33) {
            result.success(true)
            return
        }
        val granted = activity.checkSelfPermission(
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) {
            result.success(true)
            return
        }
        pendingNotificationResults.add(result)
        try {
            activity.requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                NOTIFICATION_REQUEST_CODE,
            )
        } catch (e: Exception) {
            pendingNotificationResults.remove(result)
            result.error("notification_permission_failed", e.message, null)
        }
    }

    /** MainActivity.onRequestPermissionsResult 转发到这里。 */
    fun onNotificationPermissionResult(requestCode: Int, grantResults: IntArray) {
        if (requestCode != NOTIFICATION_REQUEST_CODE) return
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        val pending = pendingNotificationResults.toList()
        pendingNotificationResults.clear()
        pending.forEach { it.success(granted) }
    }
}
