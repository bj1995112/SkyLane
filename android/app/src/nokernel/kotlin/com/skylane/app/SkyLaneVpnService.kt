package com.skylane.app

import android.content.Intent
import android.net.VpnService
import android.util.Log

/**
 * 无内核占位 VpnService（libbox.aar 缺失时编译）。
 * 正常路径下 KernelChannel.start 已先返回 core_unavailable，
 * 本服务只作 Manifest 声明的兜底：被拉起即报错并自停，
 * 绝不建立 TUN、绝不假装已连接。
 * 真实现见 kernel/SkyLaneVpnService.kt（合并后位于
 * android/app/src/kernel/kotlin/...）。
 */
class SkyLaneVpnService : VpnService() {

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
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        Log.w(TAG, "core_unavailable: libbox not bundled in this build")
        KernelState.state = "error"
        KernelEvents.emitState("error", "core_unavailable")
        stopSelf()
        return START_NOT_STICKY
    }
}
