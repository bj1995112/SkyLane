package com.bj1995112.skylane

import io.nekohasekai.libbox.Libbox

/**
 * 内核后端（有 libbox.aar 时编译，sourceSet 见 android/app/build.gradle.kts）。
 * 与 nokernel/KernelBackend.kt 二选一，接口必须保持一致。
 */
object KernelBackend {
    const val available: Boolean = true

    // TODO(libbox-api): 核对 Libbox.version() 签名。
    // 核对方法：unzip libbox.aar classes.jar 后
    //   javap -classpath classes.jar io.nekohasekai.libbox.Libbox
    fun coreVersion(): String = try {
        Libbox.version()
    } catch (_: Throwable) {
        "unavailable"
    }
}
