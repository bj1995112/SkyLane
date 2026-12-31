package com.skylane.app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * 合并说明：flutter create 生成的 MainActivity 位于
 * android/app/src/main/kotlin/com/skylane/app/MainActivity.kt，
 * 用本文件覆盖即可（仅多注册内核通道）。
 */
class MainActivity : FlutterActivity() {

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        stashLaunchAction(intent)
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        stashLaunchAction(intent)
    }

    /** App-shortcut deep link (`skylane_launch_action` extra):
     *  stash for Dart to consume on start/resume. */
    private fun stashLaunchAction(intent: android.content.Intent?) {
        val action = intent?.getStringExtra("skylane_launch_action")
        if (!action.isNullOrBlank()) {
            KernelChannel.pendingLaunchAction = action
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        KernelChannel.register(this, flutterEngine)
        SecureKeyStore.register(this, flutterEngine)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        // VPN 系统授权结果：回复挂起的 prepareVpn，Dart 侧随即
        // 自动继续启动，无需用户再点一次连接。
        KernelChannel.onVpnPermissionResult(this, requestCode, resultCode)
        // SAF 文件选择结果：读取内容回复挂起的 pickTextFile。
        KernelChannel.onPickFileResult(this, requestCode, resultCode, data)
        // SAF 保存结果：把本地备份内容写入所选文件并回复 saveTextFile。
        KernelChannel.onSaveFileResult(this, requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        // 定位权限（读 Wi-Fi 名称供自动化匹配）结果回复挂起调用。
        KernelChannel.onLocationPermissionResult(requestCode, grantResults)
        // 通知权限（Android 13+，连接前申请）结果回复挂起调用。
        KernelChannel.onNotificationPermissionResult(requestCode, grantResults)
    }
}
