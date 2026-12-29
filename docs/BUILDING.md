# SkyLane 构建与发布说明

本文说明如何在本地与 GitHub Actions 中构建 SkyLane 的 Android APK（arm64、release），如何配置发布签名，以及如何发正式版。

## 环境要求

工具链在 CI 中钉版（`.github/workflows/build-apk.yml` 顶部 `env`），本地尽量对齐：

- Flutter **3.50.4**（stable），`flutter doctor` 无 Android 相关报错
- JDK 17（Temurin 或同等发行版）
- Android SDK，含与工程 `compileSdk` 对应的平台与 build-tools；自构建 libbox 还需 NDK **28.0.13004108** 与 Go **1.26.11**（sing-box `go.mod` 要求）
- Gradle wrapper 已随仓库提交（**9.5.0**，`android/gradlew`），不要用本机 Gradle 替代
- 一台 arm64 Android 设备或模拟器（仅运行/调试时需要）

应用包名为 `com.skylane.app`，目标架构为 `arm64-v8a`。

## 本地构建

在仓库根目录执行：

```bash
flutter pub get --enforce-lockfile

# 自构建 sing-box libbox 内核 AAR（锁定版见工作流 SING_BOX_VERSION）
bash tool/fetch_libbox.sh

# 内置规则集（默认源 + 第二来源；有锁文件时校验 SHA-256）
dart run tool/bundle_rulesets.dart

flutter analyze --no-fatal-infos   # 静态检查（CI 硬门禁同款）
flutter test                       # 截图/golden 测试只作本地视觉检查
flutter build apk --release --target-platform android-arm64 \
  --split-debug-info=build/debug-info
```

构建产物位于 `build/app/outputs/flutter-apk/app-release.apk`。

说明：

- libbox AAR 体积较大且属于第三方二进制，不随仓库分发：`tool/fetch_libbox.sh` 按锁定 sing-box 版本自构建到 `android/app/libs/libbox.aar`。AAR 存在时编译 `src/kernel`（真 VpnService）；缺失时自动编译 `src/nokernel` 占位实现，仍可出包但连接会明确报内核不可用。CI 中 libbox 构建失败则整包失败，不静默出无内核包。
- 内置规则集默认只打包默认源（SagerNet）+ 第二来源（DustinWin），共 55 个 tag / 44 个唯一下载；MetaCubeX、Loyalsoldier 变体不内置，用户切换来源时应用按需下载。需要全量时加 `--all`（100 个 tag / 82 个唯一下载）。
- `assets/rulesets/*.srs` 与 `manifest.json` 是构建生成物，不入库；`tool/rulesets.lock.json` 是锁文件，必须入库（见下）。

## 规则集锁文件

`tool/rulesets.lock.json` 固定每个内置规则集的 tag、URL、大小与 SHA-256（已于 2026-12-29 用 `--update-lock --primary-only` 真实下载生成，55 条）。CI 下载后逐个校验，漂移即失败；锁文件缺失或不合法 CI 直接失败，不再警告后打包未钉 SHA 的规则集。CI 缓存规则集：key 含锁文件哈希、只认精确命中（无前缀回退）；tag 发布不走缓存永远现下载。命中时只做 `--verify-only` 校验、不联网。

上游规则集更新频繁，锁文件漂移失败是预期信号：确认是正常上游更新后刷新并同批提交：

```bash
# 必须 --primary-only：锁文件字节只认上游原始 URL，不认镜像中继
dart run tool/bundle_rulesets.dart --update-lock --primary-only
```

首次生成同理（已完成，见上）。CI 的 symbols artifact 里含生成的 `manifest.json`，其 `sets` 与锁文件同构，也可直接提交为 `tool/rulesets.lock.json`（但字节可能来自镜像，正式锁仍建议用上面的命令生成）。

## 版本号与发版

版本号单一事实源是 `pubspec.yaml` 的 `version: X.Y.Z+N`：APK 的 versionName/versionCode、发布 tag、应用内更新比较都以它为准。`lib/app/app_config.dart` 的 `version`/`buildNumber` 必须与它一致，CI 用 `tool/version_check.py` 硬校验，漂移即失败。

发正式版前先跑本地演练（不联网、不读密钥）：

```bash
python3 tool/release_rehearsal.py            # 或 --tag vX.Y.Z
```

它校验版本单一来源、拟打 tag、证书指纹钉死状态与工作流 fail-closed 断言，逐项报 `[ok]/[BLOCKED]/[manual]`；有 `[BLOCKED]` 时退出码非零。GitHub Secrets 本地无法验证，属 `[manual]` 项。

发正式版步骤：

1. 改 `pubspec.yaml` 版本（`+N` 必须递增），同步 `AppConfig`，攒齐改动一次推送 `main`，确认 CI 绿。
2. 打 tag 并推送：`git tag vX.Y.Z && git push origin vX.Y.Z`。tag 必须与 pubspec 的 versionName 一致，否则 CI 在 test job 就失败。
3. CI 构建并校验 APK 后自动创建 GitHub Release，资产为 `SkyLane-vX.Y.Z-arm64-release.apk` 与同名 `.sha256` 文件。应用内「检查更新」读 `bj1995112/SkyLane` 的 `releases/latest` 并优先挑含 arm64+release 的 APK 资产；判新以 Release 说明里的 `versionCode` 为准（缺失时回退 versionName 比较），下载后用资产 `digest` / `.sha256` 文件校验 SHA-256，不符或无校验信息拒绝安装。所以正式版不要改资产命名、不要标 prerelease，说明里的 `versionCode N` 与 SHA-256 不要删改。
4. 发布后编辑 Release 说明，补中文更新摘要。自动生成的说明中文在前、只含事实项；英文提交列表如需附上，放在中文段之后，不要把英文列表放进中文段。

带 `-` 后缀的 tag（如 `v0.1.0-beta.1`）会发布为 prerelease，`releases/latest` 不会把它推给应用内更新，适合内测。

tag 发布是 fail-closed 的：四个签名 Secrets 未配置齐全时构建直接失败，绝不发布 debug 签名正式版。Release 已存在时重跑工作流会覆盖上传资产，不重复建。

## 本地发布签名（可选）

未配置签名时，release 构建使用 debug 签名，仅适合自测，不能覆盖安装正式签名版本，也不应公开发布。

使用自有签名时，在 `android/` 目录下创建 `key.properties`（该文件已被 `.gitignore` 排除，切勿提交）：

```properties
storePassword=<keystore 密码>
keyPassword=<密钥密码>
keyAlias=skylane
storeFile=<keystore 文件的绝对路径>
```

字段名遵循 Flutter 官方约定，`android/app/build.gradle.kts` 读取此文件；文件不存在时回退 debug 签名，文件存在但字段缺失/为空或 `storeFile` 不存在时构建直接失败（fail-closed，不静默降级）。`storeFile` 建议写绝对路径，避免相对路径基准不一致。

keystore 本体同样切勿提交到仓库（`.gitignore` 已排除 `*.keystore`、`*.jks`、其 base64 文本与 `key.properties`），请离线备份；丢失 keystore 或密码将无法再发布可覆盖升级的版本。

## CI 构建（GitHub Actions）

唯一构建工作流是 `.github/workflows/build-apk.yml`（旧的精简版 `build-apk-minimal.yml` 已删除，不要恢复双工作流）。触发：推送 `main`、向 `main` 提交 PR、推送 `v*.*.*` tag、手动触发，以及 `kernel-upstream.yml` 的试构建调用。

三个 job：

1. **test（硬门禁）**：钉版 Flutter、`pub get --enforce-lockfile`、版本号单一来源校验、`flutter analyze --no-fatal-infos`（error/warning 挡出包，info 只报告）、`tool/` 的 Python 单测、`flutter test`（排除硬编码本地字体/路径的截图与 golden 测试）。不过不出包。
2. **build**：JDK 17、钉版 Flutter、校验 Gradle wrapper 版本、按 内核版本+NDK+Go+构建脚本哈希 缓存或自构建 libbox、打包内置规则集（锁校验/缓存）、按签名策略构建 arm64 APK，然后用 `apksigner verify` 与 `aapt dump badging/xmltree/permissions` 断言签名（release-signed 不得是 Android Debug 证书）、包名、版本、arm64 原生库、`allowBackup=false`、非 debuggable、minSdk=24、必备权限齐全且无意外危险权限，并校验内置规则集 manifest/.srs 真的进了包且与锁文件条数一致，生成 APK 构成报告（`tool/apk_report.py`，进 Step Summary）。
3. **release**（仅 tag）：单独持有 `contents: write`，下载 build 的 artifact，断言 tag 与 versionName 一致、dist 里恰有 1 个 APK、复核 SHA-256 且 `.sha256` 文件与 Release 说明里的 versionCode/SHA 自检通过后发布 GitHub Release。

构建速度约定：Gradle 开 `org.gradle.caching`+`parallel`（`android/gradle.properties`），CI 把依赖缓存（按构建脚本哈希）与 build cache（滚动 key，每次保存新一份）拆开缓存；libbox AAR、Flutter SDK、pub 包、规则集（见上）各自缓存；测试门禁 `--concurrency=4`；APK artifact 免压缩上传。改缓存 key 时注意 actions/cache 不可变：内容随源码变的缓存必须滚动 key，否则永远恢复旧货。

产物：

- `skylane-arm64-release-<release-signed|debug-signed>-<commit-sha>`：APK，保留 30 天。名字里的签名标记要看清，debug-signed 不可发布。
- `skylane-symbols-<commit-sha>`：R8 `mapping.txt`、Dart debug-info、APK 构成报告、apksigner 输出、规则集 manifest，保留 90 天。正式版对应的 symbols 应在过期前另行归档，崩溃栈还原靠它。

供应链约定：

- 所有第三方 action 按完整 commit SHA 钉版并带版本注释，由 `.github/dependabot.yml` 每周提更新 PR；不要改回 `@v4` 这类浮动 tag。注意 `subosito/flutter-action` 内部仍按 tag 调用 `actions/cache`，这是上游实现，仓库侧无法钉住。
- Flutter / Go / NDK / Gradle wrapper / sing-box 内核全部钉版，升级改工作流 `env` 并验证后再推。JDK 只钉到 Temurin 17 大版本，补丁版随 setup-java 浮动。
- `pubspec.lock` 必须提交，CI 用 `--enforce-lockfile` 强制锁定依赖；缺失直接失败，不浮动解析。

## 签名策略与 CI Secrets

签名按触发方式分三档：

| 触发 | 策略 |
| --- | --- |
| PR、kernel 试构建 | **绝不解签名密钥**，debug 签名；该步骤环境里没有 Secrets |
| tag 发布 | **必须**四个 Secrets 齐全，缺项直接失败 |
| main push / 手动触发 | 有 Secrets 用自有签名；完全未配置回退 debug 并标明；配置一半直接失败 |

在 GitHub 仓库页面进入 **Settings → Secrets and variables → Actions → New repository secret**，依次添加（名称必须完全一致）：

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

将该文本文件的全部内容粘贴为 `ANDROID_KEYSTORE_BASE64` 的值。base64 只是编码不是加密，该文本与 keystore 本体同等敏感，不要提交到仓库、不要发到聊天或工单中。工作流解码后用 `keytool` 预先校验密码与别名，生成的 `android/key.properties` 与 keystore 均为 600 权限且不入库。

### 证书指纹钉死（先于 Secrets）

发布签名证书的 SHA-256 指纹钉死在 `tool/release-cert.sha256`（指纹是公开值，任何已发布 APK 上 apksigner 都能读到；只有 keystore 本体与密码是秘密）。CI 对每个 release-signed 包硬断言：APK 签名者指纹、keystore 指纹必须都等于钉死值（`tool/check_signing_pin.py`），钉死值未填（`UNSET`）时 release-signed 直接失败——绝不发未钉死签名的包；debug-signed 包只警告跳过。Release 说明也会带上该指纹。

填法（在持有 keystore 的机器上，指纹可公开提交）：

```bash
keytool -list -v -keystore skylane-release.keystore -alias skylane | grep SHA256
# 把输出的指纹（冒号分隔或纯 hex 均可）写进 tool/release-cert.sha256 的唯一非注释行
```

顺序：**先填钉死值并随批推送，再设置 Secrets**，否则 Secrets 一生效 main 的 release-signed 构建就会被指纹断言拦下（这是预期 fail-closed，不是故障）。

当前状态：签名 Secrets **尚未设置**、证书指纹钉死值**尚未填写**（`UNSET`）。在此之前 main 构建是 debug 签名，tag 发布会按设计失败；两项都补齐后先手动触发一次构建确认 artifact 名含 `release-signed` 且指纹断言通过，再打正式 tag。

## 内核自动跟随

`.github/workflows/kernel-upstream.yml` 每日检查 sing-box 上游：先跑 `tool/test_singbox_upstream.py` 单测，同线小版本以目标版本试构建整包（含 test 硬门禁、不接触签名密钥），成功才 bump `build-apk.yml` 的锁定版并触发正式构建；新线大版本或试构建失败只开 Issue 通知，锁定版不动。

## 数据备份与权限面（与构建相关的约定）

- `AndroidManifest.xml` 设 `android:allowBackup="false"`：应用数据含订阅令牌、节点密码、WebDAV 凭据与内核配置，禁止云备份/设备迁移带走。换机靠应用内 WebDAV 备份或重新导入。CI 会校验此属性真的进了 APK。
- 权限只声明代码真正申请/使用的：`NEARBY_WIFI_DEVICES` 原生层从未申请，已移除；将来改走它读 SSID 时与运行时申请代码同批恢复。`POST_NOTIFICATIONS` 已声明且运行时申请已实现（连接前申请一次，见 `KernelChannel.requestNotificationPermission`）；用户拒绝时前台服务通知可能不在通知栏展示，隧道本身不受影响。

## 常见问题

- **CI 在 test job 就红**：看 analyze/test 输出，这是硬门禁的预期行为；不要用 `continue-on-error` 绕过，先修代码。截图/golden 测试失败只在本地出现，不进 CI。
- **规则集 SHA 漂移失败**：上游更新了。确认无误后按「规则集锁文件」一节刷新锁并同批提交，不要删锁文件绕过。
- **tag 发布报签名 Secrets 未配置**：按上表补齐四个 Secrets；这是 fail-closed 设计，不是故障。
- **release-signed 报证书指纹未钉死/不一致**：先按「证书指纹钉死」填 `tool/release-cert.sha256`；不一致说明 Secrets 里的 keystore 不是钉死的那把钥匙，核对后再发，不要改钉死值去迁就错钥匙（确需换钥匙须意识到旧包无法覆盖升级）。
- **构建报缺少 libbox / AAR**：确认已运行 `tool/fetch_libbox.sh`；CI 中查看 libbox 构建步骤日志。改了 `tool/fetch_libbox.sh` 会使 AAR 缓存失效重建，属预期。
- **签名校验失败（keytool 报错）**：多为 Secrets 中密码、别名与 keystore 不一致，或 base64 文本被截断/混入换行；重新生成 base64 并逐项核对。
- **安装时提示签名不一致**：设备上已有不同签名（例如 debug 签名）的同包名应用，需先卸载再安装；正式版之间应始终使用同一 keystore。
- **Gradle wrapper 版本不一致**：CI 的 `GRADLE_VERSION` 与 `android/gradle/wrapper/gradle-wrapper.properties` 必须同改；CI 不再自动生成 wrapper。
- **版本号校验失败**：`pubspec.yaml` 是单一事实源，同步 `AppConfig`，tag 用 `v<versionName>`。
