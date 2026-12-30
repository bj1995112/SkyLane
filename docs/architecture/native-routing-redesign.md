# SkyLane 策略系统重构方案

> 状态：提案 / 第一阶段基线  
> 基线提交：`f466378aec4532e94a3704fadfff1dd5670adb44`  
> 目标：让 SkyLane 的编辑能力贴近当前集成的 sing-box 内核，同时降低普通用户配置一条规则所需理解的概念数量。

## 1. 产品原则

1. **内核能力优先**：以项目实际打包的 sing-box/libbox 版本为能力基线，不虚构上游不存在的动作或字段。
2. **一条规则一个完整走向**：规则的匹配条件、动作参数、目标 outbound、启用状态和顺序都能独立编辑。
3. **简单路径优先**：常见操作在一屏完成；复杂字段收进高级区，不强迫普通用户理解内部对象。
4. **原生配置不丢字段**：暂未提供可视化控件的字段必须保留；不能因打开并保存页面而静默删除。
5. **可验证、可解释**：保存前检查字段、引用、版本能力和冲突；明确显示最终生成的配置及流量走向。
6. **渐进迁移**：旧配置、订阅导入、节点覆盖、规则集更新、命中分析和热重载能力不能因重构退化。

## 2. 信息架构

策略中心采用五个主模块：

- **路由规则**：按内核执行顺序展示所有规则。创建、复制、启停、排序、编辑匹配器、编辑动作和目标。
- **出站**：管理节点出站、selector、urltest、direct、block/reject 相关动作目标及自定义出站。节点与出站概念分开。
- **规则集**：管理来源、tag、格式、远程 URL、本地缓存、更新状态和规则引用。
- **DNS**：管理 DNS servers、DNS rules、DNS final、FakeIP 及 DNS 专属选项。
- **全局路由**：管理 route.final、默认网络策略、规则执行相关全局选项及入站关联。

命中诊断、匹配模拟、配置预览作为路由规则模块的辅助工具，不再与核心配置对象并列成为必须理解的概念。

## 3. 路由规则编辑体验

规则列表每一行至少显示：

- 名称与启用状态；
- 简明匹配摘要；
- 动作类型；
- 目标 outbound（若该动作需要）；
- 顺序位置与诊断状态。

规则编辑页分为：

### 基础
- 名称、启用状态、备注；
- 匹配逻辑：单规则字段按 sing-box 语义处理；多条件 AND/OR 使用内核支持的 logical rule 表达，不自行改变语义；
- 条件：域名、IP/CIDR、端口、网络、协议、入站、进程/应用、规则集及当前内核支持的其他 matcher；
- 每个条件支持多值、增删、取反（仅在对应原生结构支持时开放）。

### 动作
动作选择必须来自目标内核版本的能力描述。对当前版本支持的 route、reject、hijack-dns、sniff 等动作展示对应字段；不支持的字段不可生成。动作字段按动作类型动态展示。

### 目标
只有需要 outbound 的动作才显示目标选择。目标直接引用 outbound tag；可选择单个节点、selector、urltest 或自定义 outbound。现有 ExitPool 可作为便捷的组管理 UI / 兼容层，不再是每条规则必须经过的中间对象。

### 高级 / 原生
显示该规则完整 JSON；未知字段可保留和编辑。原生编辑与可视化编辑必须作用于同一份数据，不允许维护两份互相覆盖的配置。

## 4. 数据与编译架构

采用「原生配置文档 + 可视化适配器 + 验证器 + 编译/运行时」：

```text
NativeConfigDocument (JSON tree, unknown fields preserved)
        |
        +-- RuleEditorAdapter
        +-- OutboundEditorAdapter
        +-- DnsEditorAdapter
        |
Versioned Capability Registry
        |
Config Validator / Reference Resolver
        |
Node & Subscription Materializer
        |
sing-box Config Output
        |
libbox Runtime / Reload
```

### NativeConfigDocument
- 以 JSON tree（Map/List/scalar）保存 sing-box 配置；
- 未识别字段、嵌套对象和数组原样保留；
- 解析、编辑、序列化须满足 round-trip 测试；
- 采用 schema/version 元信息标记配置来源和迁移版本；
- 不将密钥写入日志或诊断信息。

### Capability Registry
- 能力按实际内核版本和构建标签声明；
- 每个 matcher、action、outbound type、字段包含可用版本、字段类型、默认值、校验器及 UI 分组；
- beta 内核升级后先更新能力表和测试，不以 UI 字符串硬编码能力。

### Adapter
- Adapter 只负责在 JSON tree 与编辑表单之间转换；
- 对不认识的字段保留 opaque payload；
- 当编辑操作会改变其父结构、可能破坏未知字段时，必须提示用户或拒绝危险变更；
- 不把原生规则强行压缩成 FlowClass 的固定字段集合。

### Compiler
- 分离「用户配置模型」与「最终运行配置」；
- 订阅节点、用户节点、策略组等 SkyLane 资源在 materialization 阶段解析为 outbounds；
- 路由规则只引用稳定 outbound tag；
- 保留现有 compile validation、fail-closed 行为、规则集安全路径校验和热重载回执；
- 输出配置需可预览、可导出、可定位到对应 UI 规则。

## 5. 旧模型兼容

当前 FlowClass / FlowAction / FlowPolicy / ExitPool 已承载旧配置、预设和订阅导入，不能直接删除。

迁移采用双向、可审计的分阶段策略：

1. 新建 NativeConfigDocument 与 round-trip 测试，不改运行路径。
2. 实现旧 RoutingProfile → NativeConfigDocument 的确定性转换，并为每条生成规则记录 legacy source ID。
3. 实现 NativeConfigDocument → 旧模型的受限转换，仅用于旧页面或回滚；无法表达的原生结构必须明确标记，不得静默降级。
4. 新编辑器只写 NativeConfigDocument；旧页面只读或通过兼容 facade 操作，逐模块切换。
5. 新旧编译结果在固定 fixtures 上做差异测试；确认等价后再切换运行路径。
6. 保留原始旧配置备份和一键回滚入口，迁移失败时不覆盖原数据。

订阅更新仍须保留节点 ID 对账、用户本地覆盖、导入范围选择和规则集来源管理。订阅提供的路由配置应作为可审阅的导入变更，不应无提示覆盖用户本地规则。

## 6. 交互导航草图

```text
策略
├── 路由规则
│   ├── 全部规则（按执行顺序）
│   ├── 规则编辑器
│   │   ├── 匹配条件
│   │   ├── 动作与参数
│   │   ├── 出站目标
│   │   └── 原生 JSON
│   ├── 匹配模拟
│   └── 命中诊断
├── 出站
│   ├── 节点出站
│   ├── Selector
│   ├── URLTest
│   └── 自定义出站
├── 规则集
├── DNS
│   ├── DNS Servers
│   ├── DNS Rules
│   └── DNS Final
└── 全局路由
    ├── Route Final
    ├── 默认网络策略
    └── 高级路由选项
```

## 7. 实施阶段与验收

### Phase 0 — 基线与回归保护
- 盘点当前模型、compiler、store、订阅导入、规则集、命中分析及相关测试；
- 建立典型 profile fixtures：默认预设、复杂 AND/OR、规则集、多出口、代理链、DNS FakeIP、reject、订阅导入；
- 保存旧编译输出作为行为基线。

**验收**：现有测试全绿；关键配置 fixture 可重复编译；无数据迁移。

### Phase 1 — 原生文档与能力注册表
- 加入 JSON tree、round-trip、未知字段保留；
- 加入按内核版本声明的 matcher/action/outbound schema；
- 实现配置路径定位与结构化诊断。

**验收**：未知字段往返无损；非法字段给出路径和原因；不同内核能力不会误显示。

### Phase 2 — 新规则列表与编辑器
- 新建规则列表、排序、启停、复制、删除；
- 新建 matcher builder 与 action builder；
- 实现规则 JSON 预览和编辑；
- 先以旧 compiler 的兼容输出运行，逐步切换单条规则。

**验收**：每条规则可以独立编辑匹配、动作、目标和顺序；可视化编辑不丢未知字段；规则顺序与内核顺序一致。

### Phase 3 — Outbound 与 DNS 编辑器
- Outbound tag 作为统一引用；
- ExitPool 转为组编辑体验和兼容层；
- DNS server/rule/final 独立编辑；
- 检查引用完整性、循环 detour 和不可用出口。

**验收**：规则可引用任意合法 outbound；DNS 规则与 route 规则不混淆；断引用有明确诊断。

### Phase 4 — 迁移与切换
- 增量迁移旧 profile；
- 新旧 compiler 差异验证；
- 增加备份、迁移报告、回滚；
- 移除已不再需要的旧 UI 和重复状态。

**验收**：旧用户数据无损迁移；失败可回滚；订阅更新、测速、命中分析和热重载行为不退化。

## 8. 明确暂不做的事

- 不一次性删除旧四层模型；
- 不承诺 sing-box 没有的真负载均衡或故障转移语义；
- 不把 Clash 规则语义直接冒充 sing-box 原生语义；
- 不在没有内核构建支持时开放仅靠配置字段无法启用的组件；
- 不以单个超大页面承载所有编辑器；
- 不在未验证配置等价前切换默认运行 compiler。

## 9. 当前已知风险与待验证项

- 当前内核文档记录的是 1.15.0-beta.6，必须将 beta 版本与 libbox 实际构建标签作为 schema 基线。
- sing-box 规则动作与 matcher 字段会随版本变化；实现前逐项核对官方配置文档及当前 libbox 构建能力。
- 部分 matcher 在 Android 上可能受系统权限、API 或内核构建标签限制，UI 必须标注条件限制。
- 原生 JSON 中的未知字段可能引用外部文件或资源；导入时需要路径安全和敏感字段保护。
- 旧配置迁移必须覆盖订阅更新、策略组选择、用户自定义规则和规则集多来源变体。

---
本文件是重构基线，不代表功能已经实现。每个 Phase 完成后更新状态、测试结果与迁移说明。
