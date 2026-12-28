# SkyLane 构建说明

本文说明如何在本地与 GitHub Actions 中构建 SkyLane 的 Android APK（arm64、release），以及如何配置发布签名。

## 环境要求

- Flutter SDK（stable 通道），并确保 `flutter doctor` 无 Android 相关报错
- JDK 17（Temurin 或同等发行版）
- Android SDK（通过 Android Studio 或命令行工具安装），含与工程 `compileSdk` 对应的平台与 build-tools
- 一台 arm64 Android 设备或模拟器（仅运行/调试时需要）

应用包名为 `com.bj1995112.skylane`，目标架构为 `arm64-v8a`。

## 本地构建

在仓库根目录执行：

```bash
flutter pub get

# 获取 sing-box libbox 内核 AAR（若仓库中存在该脚本）
bash tool/fetch_libbox.sh

flutter analyze   # 静态检查
flutter build apk --release --target-platform android-arm64
```

构建产物位于 `build/app/outputs/flutter-apk/app-release.apk`。

说明：

- libbox AAR 体积较大且属于第三方二进制，不随仓库分发，由 `tool/fetch_libbox.sh` 在构建前下载到工程约定位置。若该脚本尚不存在，说明内核集成尚未就绪，跳过此步后构建可能因缺少 AAR 失败。
- 若本地缺少 Gradle wrapper（`android/gradlew` 不存在），可用本机 Gradle 在 `android/` 目录执行 `gradle wrapper --gradle-version 8.14` 生成；版本需与工程 AGP/Kotlin 版本匹配。CI 中已自动处理此情况（见下文）。

## 本地发布签名（可选）

未配置签名时，release 构建使用 debug 签名，仅适合自测，不能覆盖安装正式签名版本，也不应公开发布。

使用自有签名时，在 `android/` 目录下创建 `key.properties`（该文件已被 `.gitignore` 排除，切勿提交）：

```properties
storePassword=<keystore 密码>
keyPassword=<密钥密码>
keyAlias=skylane
storeFile=<keystore 文件的绝对路径>
```

字段名遵循 Flutter 官方约定，`android/app` 的 Gradle 构建脚本读取此文件；文件不存在时回退 debug 签名。`storeFile` 建议写绝对路径，避免相对路径基准不一致。

keystore 本体同样切勿提交到仓库（`.gitignore` 已排除 `*.keystore`、`*.jks` 与 `key.properties`），请离线备份；丢失 keystore 或密码将无法再发布可覆盖升级的版本。

## CI 构建（GitHub Actions）

工作流文件为 `.github/workflows/build-apk.yml`，在推送到 `main`、向 `main` 提交 PR 或手动触发（workflow_dispatch）时运行，流程概要：

1. `actions/checkout` 拉取代码，`actions/setup-java` 安装 JDK 17，`subosito/flutter-action` 安装 Flutter stable（带缓存）。
2. 用 `actions/cache` 缓存 pub 包（`~/.pub-cache`）与 Gradle 缓存/发行版（`~/.gradle/caches`、`~/.gradle/wrapper`）。
3. 若仓库缺少 Gradle wrapper：`android/` 已存在时仅用 `gradle/actions/setup-gradle` 生成 wrapper（版本由工作流顶部 `GRADLE_WRAPPER_VERSION` 控制，不触碰源码）；`android/` 完全缺失时才用 `flutter create --platforms=android --org com.bj1995112` 补齐脚手架。
4. 若存在 `tool/fetch_libbox.sh` 则运行它获取 libbox AAR；不存在时仅打印警告并跳过。脚本存在但执行失败会使构建失败，以免产出缺内核的 APK。
5. `flutter pub get`，随后 `flutter analyze`。集成初期 analyze 暂设为非阻塞（`continue-on-error`），避免 lint 问题挡住出包验证；代码稳定后应改为硬门槛。
6. 配置签名（见下一节），执行 `flutter build apk --release --target-platform android-arm64`。
7. 通过 `actions/upload-artifact` 上传 APK，artifact 名形如 `skylane-arm64-release-<release-signed|debug-signed>-<commit-sha>`，保留 30 天。

## 配置 CI 发布签名 Secrets

在 GitHub 仓库页面进入 **Settings → Secrets and variables → Actions → New repository secret**，依次添加以下四个 Secrets（名称必须完全一致）：

| Secret 名 | 内容 |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | keystore 文件的 base64 文本（单行、无换行） |
| `ANDROID_KEYSTORE_PASSWORD` | keystore 密码 |
| `ANDROID_KEY_ALIAS` | 密钥别名（本项目为 `skylane`） |
| `ANDROID_KEY_PASSWORD` | 密钥密码 |

生成 base64 文本的命令（在持有 keystore 的机器上执行）：

```bash
# Linux
base64 -w0 skylane-release.keystore > skylane-release.keystore.base64.txt
# macOS
base64 -i skylane-release.keystore | tr -d '\n' > skylane-release.keystore.base64.txt
```

将该文本文件的全部内容粘贴为 `ANDROID_KEYSTORE_BASE64` 的值。base64 只是编码不是加密，该文本与 keystore 本体同等敏感，不要提交到仓库、不要发到聊天或工单中。

工作流的签名行为：

- 四个 Secrets 齐全时：解码 keystore 到 `android/skylane-release.keystore`，用 `keytool` 预先校验密码与别名，生成 `android/key.properties`（`storeFile` 为绝对路径），以自有签名构建，artifact 名含 `release-signed`。
- `ANDROID_KEYSTORE_BASE64` 已设置但其余任一缺失时：构建直接失败并指出缺失项，避免静默降级。
- 未设置 `ANDROID_KEYSTORE_BASE64` 时：删除可能残留的 `key.properties`，回退 debug 签名，日志与 Step Summary 打印警告，artifact 名含 `debug-signed`。

## 协调者集成清单（首次推送前）

以下事项需要仓库维护者在攒齐批准后统一处理，本文仅作记录：

1. 创建公开仓库 `bj1995112/SkyLane` 并推送集成后的代码（默认分支 `main`）。
2. 按上表设置四个签名 Secrets；keystore 与密码的备份存放在仓库之外的安全位置。
3. 确认 `android/app` 的 Gradle 脚本按约定读取 `android/key.properties`，且文件缺失时回退 debug 签名。
4. 确认 `tool/fetch_libbox.sh` 存在且能在 CI 无交互运行，下载的 AAR 路径与 Gradle 依赖声明一致。
5. 首次 CI 运行后检查 artifact 名中的签名标记与预期一致，并在一台 arm64 设备上安装验证。
6. 代码稳定后去掉 workflow 中 analyze 的 `continue-on-error`，并视需要把手动生成的 Gradle wrapper 提交进仓库（提交后 CI 将跳过生成步骤）。

## 常见问题

- **构建报缺少 libbox / AAR**：确认已运行 `tool/fetch_libbox.sh` 且下载成功；CI 中查看 “Fetch libbox AAR” 步骤日志。
- **签名校验失败（keytool 报错）**：多为 Secrets 中密码、别名与 keystore 不一致，或 base64 文本被截断/混入换行；重新生成 base64 并逐项核对。
- **安装时提示签名不一致**：设备上已有不同签名（例如 debug 签名）的同包名应用，需先卸载再安装；正式版之间应始终使用同一 keystore。
- **Gradle/AGP 版本不兼容**：调整工作流顶部的 `GRADLE_WRAPPER_VERSION` 使其与 `android/` 中的 AGP 版本匹配，或将正确的 wrapper 提交进仓库。
