package com.bj1995112.skylane

import io.nekohasekai.libbox.version

/**
 * 内核后端（有 libbox.aar 时编译，sourceSet 见 android/app/build.gradle.kts）。
 * 与 nokernel/KernelBackend.kt 二选一，接口必须保持一致。
 */
object KernelBackend {
    const val available: Boolean = true

    // sing-ffi 绑定（1.15+）：顶层函数 version()，无 Libbox 类。
    fun coreVersion(): String = try {
        version()
    } catch (_: Throwable) {
        "unavailable"
    }
}
