# SkyLane 路由系统代码审计

> 审计分支：`refactor/native-routing-architecture`
> 审计基线：PR #2 当前 head
> 范围：静态检查仓库目录、Dart 核心模型、编译器、策略 UI、引擎控制器、数据存储和内核接口。
> 本文是代码阅读结果，不代表已执行 Flutter 测试或 Android 真机测试。

## 1. 当前结构（已确认）

- `lib/core/models.dart`：纯 Dart 领域模型。路由采用 `FlowClass → FlowAction → FlowPolicy → ExitPool` 四层结构；另有 `CustomRule`、`RuleSetRef`、`DnsSettings`、`RoutingProfile` 等。
- `lib/core/compiler.dart`：`RoutingProfile + ProxyNode + CompileOptions` 编译为 sing-box JSON；含输入校验、结构化诊断、节点筛选、outbound tag 分配、DNS 和 route 编译。
- `lib/app/engine_controller.dart`：持有活动 profile 与节点镜像，保存配置、生成编译配置、发起连接/热重载，并处理规则集、命中分析和内核事件。
- `lib/data/app_store.dart`：持久化订阅、节点、profile、场景、设置等；当前 StoredState 有 schema migration、双代备份、损坏分区恢复和 future-schema 写入保护。
- `lib/platform/kernel_channel.dart`：Flutter ↔ Kotlin MethodChannel/EventChannel 的 Dart 封装，处理启动、停止、状态、流量、连接事件、组选择与测速事件。
- `lib/ui/pages/strategy_page.dart`：策略中心入口，目前分为总览、出口池、规则集、自定义规则、流分类、流行为、流策略、路由链、命中分析和匹配模拟。
- `lib/ui/widgets/pool_editor_sheet.dart`：出口池编辑器，负责成员选择、动态筛选、手动选择、urltest 参数和代理链编辑。

## 2. 已有能力（应保留）

1. 匹配条件已覆盖域名、后缀、关键词、正则、目标/源 CIDR、端口、进程、Android package、协议、网络、规则集、Wi-Fi SSID、私有 IP、AND/OR 与 invert。
2. 动作模型已有 route、direct、block/reject、DNS；编译器输出 sing-box route rules。
3. ExitPool 支持静态成员、动态成员筛选、排除成员、DIRECT/REJECT 成员、selector/urltest、代理链以及测速参数。
4. 编译器已有 fail-closed 保护、引用校验、节点凭据校验、规则集路径安全检查和警告。
5. 规则集、DNS/FakeIP、订阅导入、节点本地覆盖、场景模板、命中诊断、匹配模拟、热重载和回滚均有现成实现。
6. 内核文档记录的基线为 sing-box/libbox 1.15.0-beta.6；部分能力依赖构建标签，不能只按上游最新版文档开放。

## 3. 主要结构性限制（审计判断）

### 3.1 路由编辑模型不等于原生规则模型

`FlowClass` 是固定字段集合，`FlowAction` 是有限枚举，`FlowPolicy` 绑定到 `ExitPool`。这让普通场景易理解，但无法完整表达任意 sing-box route rule 的新字段、嵌套结构、动作专属参数或未来字段。

### 3.2 自定义规则是独立简化通道

`CustomRule` 与 `FlowPolicy` 分开存储和编译；编译器将用户自定义规则放在策略规则之前。新编辑器必须统一展示实际执行顺序，避免用户在不同页面维护的规则产生隐藏优先级。

### 3.3 出站与节点/出口池耦合

现有路由目标主要指向 pool id，再由 compiler 生成 selector/urltest 或节点 outbound。该设计适合节点池，但并不等价于原生 outbound graph；自定义 outbound、任意合法 detour、独立 outbound tag 需要新的资源层。

### 3.4 DNS 与路由分散在不同模型/设置

DNS 有 profile 级 `DnsSettings` 和全局 `CompileOptions`，编译器负责拼装 DNS servers/rules/final。新架构应将 DNS 原生树作为独立编辑模块，但保留现有设置到编译配置的映射与默认值兼容。

### 3.5 编译器承载过多职责

当前 compiler 不只是序列化：还做节点裁剪、出口池解析、tag 命名、链路物化、DNS 决策、规则生成和 fail-closed 诊断。第一轮不应重写它；应先把配置文档与适配器放在 compiler 前面，之后再按职责拆分 materializer/validator/emitter。

## 4. 关键风险与保护边界

- 不要直接替换 `RoutingProfile` 或 `StoredState` 的持久化格式。
- 不要让新模型与旧模型同时成为可独立写入的事实源；必须有单一写入源和明确迁移状态。
- 不能丢失订阅模板的 profile/baseProfile 三方合并、订阅更新回滚、节点 ID 对账与 NodeOverride。
- 不得破坏命中分析对内核 connection event 的 route-head/outbound chain 归因。
- 不得改变空出口池拒绝而非直连的 fail-closed 语义。
- 未知原生字段必须 round-trip 保留；诊断和日志不得输出密码、私钥、token 等敏感值。
- 能力表必须绑定实际 libbox 版本和构建标签；Tailscale 等未包含的组件不可在 UI 中伪装成可用。

## 5. 建议实施顺序

### A. 基线保护（下一项工程工作）

- 增加典型 profile fixture：预设、AND/OR、规则集、多出口、链式 detour、FakeIP、reject、自定义规则、订阅导入。
- 对每个 fixture 保存编译 JSON 的稳定快照或语义断言。
- 记录现有测试与 CI 状态；只有实际运行后才能标记通过。

### B. 原生文档层（不接管运行）

- 新建深拷贝安全的 JSON tree / NativeConfigDocument。
- 实现 parse → edit → serialize round-trip 测试，覆盖未知字段、数组顺序、null、数字/布尔值和深层嵌套。
- 定义 path-based patch API，支持增删改 route.rules、outbounds、dns.rules 等数组元素。
- 首版只读写独立文档，不改变 EngineController 的实际连接配置。

### C. 旧模型适配

- 实现 RoutingProfile → NativeConfigDocument 的确定性投影，保留 legacy source id。
- 对无法一一映射的结构明确记录限制，不进行静默降级。
- 在固定 fixture 上比较旧 compiler 输出与投影文档的语义结果。

### D. 编辑器与运行时切换

- 新规则列表直接按 route.rules 顺序展示；每条规则可独立编辑 matcher/action/outbound。
- 原生 JSON 与可视化编辑共用同一 JSON tree。
- 通过校验、差异测试和回滚后，才逐条将新文档接入 materializer/compiler。

## 6. 本次审计未完成的验证

- 未在此环境执行 `flutter test`、`flutter analyze` 或 Android Gradle build。
- 未检查真实设备上的 VPN/TUN、热重载和订阅更新。
- sing-box 字段可用性以仓库记录的 beta.6 构建为准；新增能力仍需对实际 AAR/上游配置 schema 验证。
