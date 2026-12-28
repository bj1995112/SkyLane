package com.bj1995112.skylane

import android.app.Activity
import android.content.Intent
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
    @Volatile var startedAtEpochMs: Long = 0L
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

    fun emitLog(level: String, message: String) {
        emit(
            mapOf(
                "type" to "log",
                "level" to level,
                "message" to message,
                "epochMs" to System.currentTimeMillis(),
            ),
        )
    }

    fun emitTraffic(stats: Map<String, Any?>) {
        emit(stats + ("type" to "traffic"))
    }
}

/**
 * Flutter ↔ Kotlin 通道注册。接口约定见 docs/kernel-integration.md 第 3 节。
 * 在 MainActivity.configureFlutterEngine 中调用 [register]。
 */
object KernelChannel {
    private const val METHOD_CHANNEL = "com.bj1995112.skylane/kernel"
    private const val EVENT_CHANNEL = "com.bj1995112.skylane/kernel_events"
    const val VPN_REQUEST_CODE = 1002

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
                            val intent = Intent(activity, SkyLaneVpnService::class.java)
                                .setAction(SkyLaneVpnService.ACTION_START)
                                .putExtra(SkyLaneVpnService.EXTRA_CONFIG_JSON, config)
                                .putExtra(
                                    SkyLaneVpnService.EXTRA_PROFILE_NAME,
                                    call.argument<String>("profileName"),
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
                                KernelState.state = "error"
                                KernelEvents.emitState("error", e.message)
                                result.error("start_failed", e.message, null)
                            }
                        }
                    }
                    "stop" -> {
                        if (KernelState.state != "stopped") {
                            val intent = Intent(activity, SkyLaneVpnService::class.java)
                                .setAction(SkyLaneVpnService.ACTION_STOP)
                            activity.startService(intent)
                        }
                        result.success(true)
                    }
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

    private fun trafficStats(): Map<String, Any?> {
        // TODO(kernel): 接入 libbox 流量统计。候选路径：
        // CommandServer 的 status 订阅（CommandClient）或 clash_api
        // 的 /traffic；接入时二选一并在此填充真实值，同时由服务侧
        // 每秒 emitTraffic。MVP 先返回全 0 占位。
        return mapOf(
            "uplinkBytes" to 0L,
            "downlinkBytes" to 0L,
            "uplinkBps" to 0L,
            "downlinkBps" to 0L,
        )
    }
}
