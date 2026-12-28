# android-src（待合并脚手架）

本目录是 sing-box 内核集成的 Android 侧自有代码，**尚未合并进
`android/`**。原因：CI 现逻辑是 `android/` 缺失时才 `flutter create`
补脚手架；手写 `android/` 若不完整（缺 Gradle wrapper 二进制等）
会直接断构建。完整说明见 `docs/kernel-integration.md`。

## 文件清单

| 文件 | 合并目标 |
|---|---|
| `kotlin/com/bj1995112/skylane/SkyLaneVpnService.kt` | `android/app/src/main/kotlin/com/bj1995112/skylane/` |
| `kotlin/com/bj1995112/skylane/KernelChannel.kt` | 同上 |
| `kotlin/com/bj1995112/skylane/MainActivity.kt` | 覆盖模板生成的 MainActivity |
| `AndroidManifest.xml` | 与模板 Manifest 合并权限与 service 声明 |
| `app-build.gradle.kts.snippet` | 并入 `android/app/build.gradle.kts` |

另有：`lib/platform/kernel_channel.dart`（Dart 通道封装，已在工程内）、
`tool/fetch_libbox.sh`（CI 自构建 libbox.aar 草案）。

## 合并步骤（正式接入时）

1. 本地或 CI 跑 `flutter create --platforms=android
   --project-name skylane --org com.bj1995112 .` 生成标准 `android/`，
   把生成结果提交进仓库（此后 CI 不再补脚手架）。
2. 按上表覆盖/合并本目录文件，删除 `android-src/`。
3. CI 工作流加 libbox 构建步骤（`tool/fetch_libbox.sh` + 按版本缓存），
   确认 `android/app/libs/libbox.aar` 产出后再跑 flutter build。
4. 对着实际 AAR 的 classes.jar 核对 Kotlin 桩中
   `TODO(libbox-api)` 标注的签名，编译通过后真机验证
   （清单见 docs/kernel-integration.md 第 4 节）。
