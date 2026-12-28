# sing-box 内核集成（libbox）

状态：`android/` 标准脚手架已生成并合并内核代码（2026-12-28，
Flutter 3.50.4 模板，包名 com.bj1995112.skylane，minSdk 24，
kernel/nokernel 条件 sourceSets）；完整版工作流已含 libbox
自构建段（本地 `.github/workflows/build-apk.yml`，待浏览器替换
仓库精简版）；本地无 Android SDK 未编译验证，未真机验证。
核实日期：2026-12-28。

无内核包约定：libbox.aar 缺失时编译 nokernel 占位实现，
`start` 返回 `core_unavailable` 错误、状态推送 error、
`getCoreVersion` 返回 `"unavailable"`，不假装连接。
CI 中 libbox 构建失败则整包失败，不静默出无内核包。

## 1. libbox AAR 获取渠道核实

### 结论（推荐渠道）

**在 CI 中从官方源码锁定 tag 自构建 libbox.aar**，不下载第三方预编译 AAR，
不把 AAR 提交进仓库。理由：官方没有面向第三方客户端的 AAR 分发渠道
（见下），自构建是官方 Android 客户端与同类开源客户端的通行做法，
且能锁定版本、记录校验和、满足 GPL-3.0 的对应源码要求。

### 各渠道核实结果

| 渠道 | 是否存在 | 说明 |
|---|---|---|
| SagerNet 官方 GitHub Release 附带 AAR | 否 | `SagerNet/sing-box` 的 Release 资产是各平台 sing-box 二进制与官方 GUI 客户端（SFA/SFI/SFM/SFW）安装包，不含供第三方嵌入的 `libbox.aar`。官方 Android 客户端 `sing-box-for-android` 在其构建时消费本地 `app/libs/libbox.aar`，该文件由 sing-box 源码构建产出、不随仓库分发。 |
| Maven Central / Google Maven | 否 | 未发现 SagerNet 官方发布的 libbox Maven 坐标。搜索到的同名/近名包均为第三方，未核实来源前不要用。 |
| 第三方预编译 AAR（各 sing-box 客户端仓库/镜像） | 有，但不推荐 | 来源与构建参数不可控，无法确认 build tags、是否含改动；且与 GPL 对应源码义务脱节。 |
| 自构建（gomobile bind） | 是，官方路径 | sing-box 仓库 `Makefile` 提供 `lib_install`（安装 SagerNet 版 gomobile/gobind）与 `lib_android`（`go run ./cmd/internal/build_libbox -target android`）。产出 `libbox.aar`（主变体，minSdk 23/24，随版本变化）与 `libbox-legacy.aar`（minSdk 21，无 naive outbound）。SkyLane 只需主变体。 |

自构建前置条件（据上游构建脚本与同类项目实测）：

- Go（版本以目标 tag 的 `go.mod` 为准，不要用 GOTOOLCHAIN 自动下载覆盖）
- OpenJDK 17（`JAVA_HOME` 指向它）
- Android SDK + NDK r28（`28.0.13004108` 为上游 ffi 配置所指版本）
- SagerNet gomobile/gobind（`make lib_install` 按 Makefile 锁定版本安装，
  不要用 `golang.org/x/mobile` 原版替代）
- build tags 由 `cmd/internal/build_libbox/main.go` 的 `sharedTags` 决定，
  不要手写/硬编码 tags，升级版本时以该文件为准。

参考命令（CI 中执行，见 `tool/fetch_libbox.sh` 草案）：

```bash
git clone --depth 1 --branch v1.14.11 https://github.com/SagerNet/sing-box.git
cd sing-box
make lib_install
make lib_android
cp libbox.aar "$SKYLANE/android/app/libs/"
sha256sum libbox.aar   # 记录到构建日志/Release 说明
```

### 版本

- 当前稳定线最新：**v1.14.11**（2026-12-23 发布）。
- 预发布线：v1.15.0-beta.6（2026-12-24），不用于正式包。
- SkyLane 引擎编译器目标为 sing-box ≥1.12 格式、已按 1.14 调整
  （见 `lib/core/compiler.dart` 注释），锁定 **v1.14.11** 与之匹配。
- 内核版本集中配置：CI 变量/脚本常量 `SING_BOX_VERSION` 一处，
  设置页显示值由通道 `getCoreVersion` 运行时读取 `Libbox.version()`，
  不在 Dart 侧写死（`app_config.dart` 的 `coreVersionLabel` 仅作占位）。

### 校验方式

官方不为 AAR 提供校验和（因为不分发 AAR），校验靠构建链本身：

1. 锁定 tag + 记录克隆到的 commit SHA，构建日志留存。
2. 产出后计算 `libbox.aar` 的 SHA-256，写入 CI Step Summary 与
   Release 说明；同版本重建应可复现比对（gomobile 构建含时间戳时
   哈希可能不同，此时以 commit + 工具链版本为可信锚点）。
3. 运行时用 `Libbox.version()` 回读版本，设置页展示并与锁定值核对。
4. 若将来改用任何预下载二进制，必须先有官方公布的 SHA-256 再接入。

### 许可证

sing-box / libbox 为 **GPL-3.0-or-later**。SkyLane 以 GPL-3.0 发布、
公开源码，满足 copyleft；发版时在 Release 说明中注明所含 sing-box
版本与上游仓库链接，履行对应源码告知。不要闭源分发含 libbox 的包。

### 来源

- sing-box 官方仓库与 Release：https://github.com/SagerNet/sing-box/releases/tag/v1.14.11
- 上游 Makefile 的 `lib_install` / `lib_android` 目标（raw 镜像）：
  https://raw.githubusercontent.com/juewuy/sing-box/building/Makefile
- libbox 平台接口结构（第三方整理，接入时以 AAR 内 classes.jar 为准）：
  https://singbox-internals.hidandelion.com/advanced/platform.html
- 同类开源客户端 CI 自构建 libbox 的实测记录：
  https://github.com/joyproxy/joyproxy-client-android
  https://github.com/hightemp/proxy_switcher_vpn/blob/HEAD/docs/spikes/SPIKE-001-sing-box-android.md

## 2. 架构

```
Flutter (Dart)                Kotlin (android)              libbox (Go)
──────────────                ────────────────              ───────────
引擎编译 config JSON ──通道──▶ SkyLaneVpnService ──▶ CommandServer
UI 状态/流量/日志   ◀─通道──  PlatformInterface 实现 ◀── 回调(openTun 等)
                              VpnService.Builder 建 TUN
                              protect(fd) 防回环
```

- TUN 由 Android `VpnService.Builder` 按 libbox 回调的 `TunOptions`
  （地址/路由/DNS/MTU/分应用）建立，fd 交回 libbox。
- 出站 socket 经 `autoDetectInterfaceControl(fd)` 调 `protect(fd)`，
  避免流量回环进 TUN。
- 生命周期用 libbox `CommandServer`：`startOrReloadService(config,
  OverrideOptions())` 启动/热重载，`closeService()` 停止。
  （1.13+ 官方客户端即此形态；确切签名接入时以 AAR 为准核对。）
- 前台服务 + 常驻通知保活；`onRevoke` 时停内核并更新状态。

## 3. Flutter ↔ Kotlin 通道接口

通道名：`com.bj1995112.skylane/kernel`（MethodChannel）
事件通道：`com.bj1995112.skylane/kernel_events`（EventChannel）

### 方法（Dart → Kotlin）

| 方法 | 参数 | 返回 | 说明 |
|---|---|---|---|
| `prepareVpn` | — | `bool` | 调 `VpnService.prepare()`；已授权立即返回 true，未授权拉起系统授权页并挂起等待 `onActivityResult`：允许返回 true（Dart 侧自动继续启动，只需点一次连接），取消返回 false |
| `start` | `configJson: String`, `profileName: String?` | `bool` | 写配置、启动前台 VpnService 并 `startOrReloadService`；已运行时等价于 reload |
| `stop` | — | `bool` | `closeService`、关 TUN、停前台服务 |
| `getStatus` | — | `Map` | `{state, sinceEpochMs, coreVersion, profileName}`，state ∈ `stopped/starting/running/stopping/error` |
| `getCoreVersion` | — | `String` | `Libbox.version()`；AAR 缺失时返回 `"unavailable"` |
| `getTrafficStats` | — | `Map` | `{uplinkBytes, downlinkBytes, uplinkBps, downlinkBps}`，累计值 + 近 1s 速率；无数据返回全 0 |

### 事件（Kotlin → Dart，EventChannel 推送 Map）

| type | 字段 | 说明 |
|---|---|---|
| `state` | `state`, `message?` | 状态机变化（含 error 原因） |
| `traffic` | 同 `getTrafficStats` | 运行中约 1s 一次 |
| `log` | `level`, `message`, `epochMs` | libbox `writeLog` 转发，Dart 侧环形缓冲 |

约定：

- 所有方法在主线程应答，耗时操作（启停内核）放服务线程，结果经
  事件通道回报，`start/stop` 的 bool 仅表示请求已受理。
- 错误统一以 `PlatformException(code, message)` 返回，
  code ∈ `vpn_permission_denied / core_unavailable / invalid_config / internal`。
- Dart 侧封装见 `lib/platform/kernel_channel.dart`。

## 4. 合并进 CI 前的风险点

1. **脚手架完整性**（已解决）：`android/` 由 `flutter create`
   生成并合并内核代码，自带 Gradle wrapper 二进制；提交后 CI
   不再补脚手架。注意快照推送须包含 `gradle-wrapper.jar` 与
   mipmap PNG 等二进制文件。
2. **libbox API 签名漂移**：`PlatformInterface` 方法集随版本增减
   （如 LocalDNSTransport、WIFI 状态、系统证书等）。Kotlin 桩按
   1.13/1.14 形态手写，接入时必须对着实际 AAR 的 `classes.jar`
   逐方法核对，缺实现会编译失败——这是预期的第一道校验。
3. **构建时长与缓存**：gomobile 全量构建 libbox 耗时显著（四 ABI
   更甚）。CI 应只构建 arm64（与出包 ABI 一致）、按
   `SING_BOX_VERSION` + 工具链版本做 Actions cache，命中时跳过。
4. **NDK/Go 版本锁定**：NDK r28、JDK 17、Go 以 `go.mod` 为准；
   runner 预置环境变量（如 `ANDROID_NDK_HOME` 指向其它版本）
   可能覆盖锁定值，脚本中显式 export 并打印版本。
5. **minSdk**：主变体 libbox 要求 minSdk 23/24（随版本），
   Flutter 模板默认 minSdk 可能更低，合并时在
   `android/app/build.gradle.kts` 显式设 `minSdk = 24`。
6. **签名回退**：`key.properties` 存在才用自有签名，否则 debug；
   逻辑已并入 `android/app/build.gradle.kts`，
   与完整版工作流的 Secrets 段对齐，设好 Secrets 即启用。
7. **真机验证清单**：VPN 授权弹窗、TUN 建立、protect 防回环、
   断网/切网重连、`onRevoke`、前台通知、每应用代理、DNS 泄漏
   检查——模拟器只能验一部分，必须真机过一遍再发正式包。

## Config 兼容性验证（sing-box 1.14）

编译器输出以随包内核版本为准：dns/block outbound 已于 sing-box 1.13
移除，拦截用 route rule `action: reject`，DNS 劫持用 `hijack-dns`，
WireGuard 用 `endpoints`（1.11+ 格式）。

改编译器后用官方二进制强验证：

```sh
dart run tool/gen_check_config.dart > /tmp/config.json
sing-box check -c /tmp/config.json   # 版本须与随包内核一致
```

`tool/gen_check_config.dart` 生成覆盖全部协议、WireGuard endpoint、
预置策略（含 block→reject）与远程规则集引用的代表性 config；
`sing-box check` 不下载规则集。2026-12-28 已用 v1.14.11 官方
linux-amd64 二进制验证通过（含三预置、空节点、FakeIP 开/关变体）。
