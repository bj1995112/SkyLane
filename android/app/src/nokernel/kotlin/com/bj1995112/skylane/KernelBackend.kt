package com.bj1995112.skylane

/**
 * 内核后端（无 libbox.aar 时编译，sourceSet 见 android/app/build.gradle.kts）。
 * 保证无内核也能编译出包；start 通道返回 core_unavailable 明确错误态。
 * 与 kernel/KernelBackend.kt 二选一，接口必须保持一致。
 */
object KernelBackend {
    const val available: Boolean = false

    fun coreVersion(): String = "unavailable"
}
