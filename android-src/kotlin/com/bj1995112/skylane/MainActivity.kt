package com.bj1995112.skylane

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * 合并说明：flutter create 生成的 MainActivity 位于
 * android/app/src/main/kotlin/com/bj1995112/skylane/MainActivity.kt，
 * 用本文件覆盖即可（仅多注册内核通道）。
 */
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        KernelChannel.register(this, flutterEngine)
    }
}
