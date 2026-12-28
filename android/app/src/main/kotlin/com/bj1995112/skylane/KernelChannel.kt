package com.bj1995112.skylane

import android.app.Activity
import android.content.Intent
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

    fun register(activity: Activity, engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "prepareVpn" -> {
                        val intent = VpnService.prepare(activity)
                        if (intent == null) {
                            result.success(true)
                        } else {
                            activity.startActivityForResult(intent, VPN_REQUEST_CODE)
                            // 授权结果由用户在系统页决定；Dart 侧随后
                            // 再次调用 prepareVpn 确认。此处先回 false。
                            result.success(false)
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
