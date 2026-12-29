# sing-box 内核集成（libbox）

状态：`android/` 标准脚手架已生成并合并内核代码（2026-12-28，
Flutter 3.50.4 模板，包名 com.skylane.app，minSdk 24，
kernel/nokernel 条件 sourceSets）；完整版工作流
`.github/workflows/build-apk.yml` 已在仓库运行（含 libbox
自构建段）；CI 已多次出包，用户已真机确认连接成功、流量真实
上报（2026-12-29）。签名 Secrets 尚未设置，现有包为 debug
签名、无正式 Release（见 docs/BUILDING.md）。
核实日期：2026-12-29。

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
- sing-ffi（`go tool sing-ffi`，版本由 go.mod tool 指令锁定；
  1.15 起替代 gomobile）
- build tags 由 `experimental/libbox/ffi.json` 决定，
  不要手写/硬编码 tags，升级版本时以该文件为准。

参考命令（CI 中执行，见 `tool/fetch_libbox.sh`）：

```bash
git clone --depth 1 --branch v1.15.0-beta.6 https://github.com/SagerNet/sing-box.git
cd sing-box
go tool sing-ffi build experimental/libbox/ffi.json \
  --set VERSION=1.15.0-beta.6 --set OUT="$PWD/build/ffi" \
  --platform android-main --target arm64
cp build/ffi/libbox.aar "$SKYLANE/android/app/libs/"
sha256sum build/ffi/libbox.aar   # 记录到构建日志/Release 说明
```

### 版本

- 当前稳定线最新：v1.14.11（2026-12-23 发布）。
- SkyLane 锁定预发布线 **v1.15.0-beta.6**（2026-12-24）：
  libbox API 大改（sing-ffi 绑定、切片代迭代器、顶层函数、
  LocalDNSTransport suspend 化、ConnectionEvents 不透明化），
  Kotlin 服务层已按官方客户端用法适配；config 格式兼容
  （WireGuard `allowed_ips` 弃用、1.17 移除，现仍可用）。
  正式发版前评估回退稳定线或等 1.15 正式版。
- 内核版本集中配置：CI 变量/脚本常量 `SING_BOX_VERSION` 一处，
  设置页显示值由通道 `getCoreVersion` 运行时读取顶层函数 `version()`，
  不在 Dart 侧写死（`app_config.dart` 的 `coreVersionLabel` 仅作占位）。

### 校验方式

官方不为 AAR 提供校验和（因为不分发 AAR），校验靠构建链本身：

1. 锁定 tag + 记录克隆到的 commit SHA，构建日志留存。
2. 产出后计算 `libbox.aar` 的 SHA-256，写入 CI Step Summary 与
   Release 说明；同版本重建应可复现比对（gomobile 构建含时间戳时
   哈希可能不同，此时以 commit + 工具链版本为可信锚点）。
3. 运行时用 `version()` 回读版本，设置页展示并与锁定值核对。
4. 若将来改用任何预下载二进制，必须先有官方公布的 SHA-256 再接入。

### 许可证

sing-box / libbox 为 **GPL-3.0-or-later**。SkyLane 以 GPL-3.0 发布、
公开源码，满足 copyleft；发版时在 Release 说明中注明所含 sing-box
版本与上游仓库链接，履行对应源码告知。不要闭源分发含 libbox 的包。

### 来源

- sing-box 官方仓库与 Release：https://github.com/SagerNet/sing-box/releases/tag/v1.15.0-beta.6
- 上游 Makefile 的 `lib_android` 目标与 `experimental/libbox/ffi.json`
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

通道名：`com.skylane.app/kernel`（MethodChannel）
事件通道：`com.skylane.app/kernel_events`（EventChannel）

### 方法（Dart → Kotlin）

| 方法 | 参数 | 返回 | 说明 |
|---|---|---|---|
| `prepareVpn` | — | `bool` | 调 `VpnService.prepare()`；已授权立即返回 true，未授权拉起系统授权页并挂起等待 `onActivityResult`：允许返回 true（Dart 侧自动继续启动，只需点一次连接），取消返回 false |
| `start` | `configJson: String`, `profileName: String?` | `bool` | 配置先落 filesDir 待启动文件、Intent 只带 token（避开 Binder ~1MB 上限），服务消费文件后 `startOrReloadService`；已运行时等价于 reload。启停清理在跨实例共享的串行队列上执行，停止的 closeService 中断不排队 |
| `stop` | — | `bool` | `closeService`、关 TUN、停前台服务 |
| `getStatus` | — | `Map` | `{state, sinceEpochMs, coreVersion, profileName}`，state ∈ `stopped/starting/running/stopping/error` |
| `getCoreVersion` | — | `String` | `Libbox.version()`；AAR 缺失时返回 `"unavailable"` |
| `getTrafficStats` | — | `Map` | `{uplinkBytes, downlinkBytes, uplinkBps, downlinkBps}`，累计值 + 近 1s 速率；无数据返回全 0 |
| `getDeviceState` | — | `Map` | 自动化信号 `{ssid?, wifiConnected, charging, batteryLevel?}`；SSID 在 Android 10+ 无精确定位权限时为 null |
| `requestLocationPermission` | — | `bool` | 请求精确定位权限（仅为读 Wi-Fi SSID 匹配自动化规则）；挂起等待 `onRequestPermissionsResult` |
| `urlTestGroup` | `groupTag: String` | `bool` | 触发某出站组（池 tag）的 urltest 扫描；结果经 `groups` 事件上报。内核未运行返回 false |
| `selectOutbound` | `groupTag: String`, `outboundTag: String` | `bool` | libbox `CommandClient.SelectOutbound` 活切换手动 selector 当前项，不重载配置；仅 manual 池、目标为成员时 Dart 侧才走此路，失败自动回退热重载。内核未运行返回 false |
| `syncPlatformSettings` | `autoConnectOnBoot: bool`, `killSwitchEnabled: bool` | — | 把开机自连等设置同步到平台 prefs（BootState），BootReceiver 无 Dart 侧也可读 |
| `installApk` | `path: String` | `String` | FileProvider 把下载的更新 APK 交系统安装器；未授「安装未知应用」时打开系统设置并回 `permission`，成功回 `installing` |

### 事件（Kotlin → Dart，EventChannel 推送 Map）

| type | 字段 | 说明 |
|---|---|---|
| `state` | `state`, `message?` | 状态机变化（含 error 原因） |
| `traffic` | 同 `getTrafficStats` | 运行中约 1s 一次 |
| `log` | `level`, `message`, `epochMs` | libbox `writeLog` 转发，Dart 侧环形缓冲 |
| `connections` | `events[]`（含 `source/inbound/inboundType/user/processInfo{processId,userId,userName,processPath,packageNames,appNames}`） | 连接增量事件（命中分析 + 洞察来源应用归属；编译器恒发 `route.find_process: true`，Kotlin 透传 libbox `Connection` 的来源字段并用 PackageManager 解析应用名，绑定名按 sing-ffi 形态、CI 编译验证） |
| `groups` | `groups[]`（`tag/type/selected/items[]`，item 含 `urlTestDelayMs/urlTestTimeSec`） | CommandGroup 订阅：经代理 urltest 延迟上报，Dart 按 tag 映射回节点并持久化 |

约定：

- 所有方法在主线程应答，耗时操作（启停内核）放服务线程，结果经
  事件通道回报，`start/stop` 的 bool 仅表示请求已受理。
- 错误统一以 `PlatformException(code, message)` 返回，
  code ∈ `vpn_permission_denied / core_unavailable / invalid_config / internal`。
- Dart 侧封装见 `lib/platform/kernel_channel.dart`。
- **设置真消费**：全局设置经 `CompileOptions` 编译进 config
  （TUN stack/MTU、kill switch=`strict_route`、局域网 mixed
  `0.0.0.0`+users、分应用 `include/exclude_package`、TLS 全局
  默认、防泄漏开关），运行中改设置自动热重载。分应用在 openTun
  映射 `addAllowed/DisallowedApplication`（Android 禁止混用
  两表，include 模式下自身包名靠不在允许表内排除）。
- **开机自连**：`start` 把最后配置存 BootState（filesDir +
  prefs `wasConnected`），显式 `stop` 清除；BootReceiver 在
  BOOT_COMPLETED 时若开关开启且关机前连接中，直接拉起服务；
  Always-on VPN 以 null intent 拉起服务时同样恢复保存配置。
  VPN 授权失效/系统拒绝前台服务时发通知请手动连接。
- **Wi-Fi SSID 条件**：`wifi_ssid` 路由规则由内核调
  `readWIFIState()`（API 31+ 优先 transportInfo）；读真实 SSID
  需精确定位或附近 Wi-Fi 权限，设置页「分应用与 Wi-Fi」可授权
  并显示当前 SSID。

## 4. CI 与真机验证状态（原合并前风险点）

1. **脚手架完整性**（已解决）：`android/` 由 `flutter create`
   生成并合并内核代码，自带 Gradle wrapper 二进制；提交后 CI
   不再补脚手架。注意快照推送须包含 `gradle-wrapper.jar` 与
   mipmap PNG 等二进制文件。
2. **libbox API 签名漂移**：`PlatformInterface` 方法集随版本增减
   （如 LocalDNSTransport、WIFI 状态、系统证书等）。服务层已移植
   官方 sing-box-for-android 最新版并按随包 beta.6 API 子集适配；
   升内核时仍须对着实际 AAR 的 `classes.jar` 逐方法核对，缺实现
   会编译失败——这是预期的第一道校验。
3. **构建时长与缓存**：全量构建 libbox 耗时显著。CI 已只构建
   arm64（与出包 ABI 一致）、按 `SING_BOX_VERSION` + NDK + Go +
   构建脚本哈希做 Actions cache，命中时跳过。
4. **NDK/Go 版本锁定**：NDK r28、JDK 17、Go 以 `go.mod` 为准；
   runner 预置环境变量（如 `ANDROID_NDK_HOME` 指向其它版本）
   可能覆盖锁定值，脚本中显式 export 并打印版本。
5. **minSdk**：主变体 libbox 要求 minSdk 24，
   `android/app/build.gradle.kts` 已显式设 `minSdk = 24`，CI 断言
   APK 的 sdkVersion 为 24。
6. **签名回退**：`key.properties` 存在才用自有签名，否则 debug；
   逻辑已并入 `android/app/build.gradle.kts`，
   与完整版工作流的 Secrets 段对齐，设好 Secrets 即启用。
7. **真机验证清单**：VPN 授权与连接成功已真机确认；正式发包前
   仍须真机过一遍 TUN 建立、protect 防回环、断网/切网重连、
   `onRevoke`、前台通知、每应用代理、DNS 泄漏检查与 R8 包的
   连接/扫码/开机自连。

## Config 兼容性验证（sing-box 1.15）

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
`sing-box check` 不下载规则集。2026-12-28 已用 v1.15.0-beta.6 官方
linux-amd64 二进制验证通过（代表性 config check + run 启动）。

## 5. 内核自动跟随上游（2026-12-29）

单内核 sing-box，不热替换、不多内核共存；更新走整包覆盖。
`.github/workflows/kernel-upstream.yml` 每日 03:30 CST 检查
SagerNet/sing-box releases，判定逻辑在 `tool/singbox_upstream.py`
（单测 `tool/test_singbox_upstream.py`）：

- 同线小版本（同 major.minor，如 1.15.0-beta.7 / 1.15.0 / 1.15.1）：
  先以目标版本试构建整包（build-apk.yml 的 `sing_box_version`
  输入覆盖锁定版），成功才 bump 锁定版并派发正式构建出包；
  试构建失败只开 Issue 通知，锁定版不动、不发坏包。
- 新线大版本（如 1.16）：只开 Issue 通知，人工核对 libbox API
  与 config 弃用项后手动 bump。
- 锁定版是预发布时跟随同线预发布/正式版；锁定版转正后只跟
  正式版，同线 beta 不会自动进入。

## 6. 崩溃自愈与配置回滚（2026-12-29）

Kotlin 服务层（`SkyLaneVpnService` + `BootState`），无 Dart 也生效：

- 候选 / 上次可用分离：新配置先存候选，`startOrReloadService`
  真跑起来才晋升 last-known-good。开机自连与 Always-on 只恢复
  上次可用配置，坏配置不会覆盖它、不会开机死循环。
- 启动失败先回滚上次可用配置（一次）；无可回滚或回滚也失败，
  按 2s/5s/15s 退避自动重启，10 分钟内最多 3 次，次数持久化
  （原生崩溃杀进程后 sticky 重启也计数），稳定运行 60s 后重置。
- 运行中内核自行停止（serviceStop 回调）走同一退避重启；
  用户手动断开、撤销 VPN 授权不自愈。预算耗尽才报 error 停服，
  提示手动重连，不无限循环。
- 启动看门狗（25s）中断后按启动失败处理（回滚/退避），
  不再把迟到的返回误报为 running。

## 7. 官方服务层移植（2026-12-29）

服务层按官方 sing-box-for-android `bg/` 核心五件套结构移植
（官方 HEAD `39bf570`，1.15 线、版本名 1.15.0-beta.7；随包内核
仍锁定 v1.15.0-beta.6，只用 beta.6 已有 libbox API 子集）。
GPL-3.0，来源与改动见各文件头与 `NOTICE.md`。MethodChannel 与
UI 不变。

- `bg/BoxService.kt`：CommandServer 生命周期、setup、Doze
  idle pause/wake、CommandServerHandler 回调；官方
  profile/database/binder 依赖以 Host 回调桩替换（配置经现有
  通道下发，状态/自愈留在 VPN 服务）。
- `SkyLaneVpnService.kt`（官方 VPNService 对应物）：openTun、
  protect、系统代理真实状态/切换重载、前台通知停止按钮、
  状态机/回滚/自愈、CommandClient 事件转发。
- `bg/PlatformInterfaceWrapper.kt`：PlatformInterface 默认实现
  （findConnectionOwner、getInterfaces 含 dnsSearchDomain 与
  IPv6 zone 剥离、readWIFIState）；root/shell/bridge/
  auto-redirect/neighbor 无 root 客户端，桩为不支持并明示，
  相关配置项（gateway_mac、平台 shell 等）不可用。
- `bg/DefaultNetworkMonitor.kt`：默认接口监控（bestMatching/
  requestNetwork 分级、首报、重试、兜底扫描、listener 关闭锁）。
- `bg/LocalResolver.kt`：平台本地 DNS（DnsResolver 绑定底层
  网络，失败回 SERVFAIL 不挂启动）。

升 beta.7 时须核对：`tailscaleHostname()` 已改名
`deviceHostname()`；`needWIFIState()` 权限门、通知
subtitle/openURL/typeName、TunOptions 路由地址分级、
CommandServer goClose/setError 等新增面逐项对绑定生成结果，
不要假设签名不变。本地无 Android SDK，Kotlin 靠 CI 编译，
首次出包须真机验连接/切网/Doze/系统代理切换。
