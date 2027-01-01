# 代理页标准卡

代理页三段（订阅 / 出口 / 全部节点）共用一套卡标准，与首页区块卡
「一壳、一头、三问四字段、一钮、不重复」同规。实现：
`lib/ui/widgets/proxy_card_standard.dart`，测试：
`test/proxy_card_standard_test.dart`。

## 结构

- **一壳**：`SkyCard` 外观走卡样式配置（全局 < 范围 < 单卡 slot）；
  无 provider（隔离测试）时同结构 plain 表面。
- **一头**：标题左（关键名称不截断，长名在手机宽度下控件下移右对齐），
  调色板 + 可选额外控件（订阅 ⋯ 菜单）+ 折叠胶囊右，折叠/展开同头。
- **折叠摘要**：至多 4 个真实字段（按卡类型取真实项，不跨卡通用），
  右端至多一个主操作；展开后主操作隐藏，操作段持有同一入口，不重复。
  - 订阅：属性 / 格式 / 节点 / 更新，主操作 更新（手动添加为测速）。
  - 出口池 / 单一：模式 / 当前 / 成员（含测速时间）/ 延迟，
    主操作 测速。字段口径与首页同一池卡一致（`PoolCardFields`）。
  - 全部节点：节点 / 筛选 / 排序 / 当前，主操作 筛选。
- **展开三段**：统一为 **信息 / 内容 / 操作**，段标题与间距一致
  （`ProxyCardStandard.sectionTitles/sectionGap/sectionTitleGap`）。
  - 订阅：信息 = 属性/主机/更新，内容 = 流量配额，
    操作 = 启用开关 / 测速 / 更新。
  - 出口池 / 单一：信息 = `PoolCardFields` 字段集（不重复卡名），
    内容 = 共享 `PoolExpansionPanel` 原样（选节点复用标准模板），
    操作 = 出口类型动作 / 使用本池的规则 / 显示在首页（单一为改专属/改共用）。
  - 全部节点：信息 = 搜索 / 筛选排序 / 说明 / 显示计数，
    内容 = 节点行（条目节点卡本身不改规矩，只统一容器；懒加载 sliver
    与全宽行宽保持），操作 = 分页（显示更多 / 已显示全部）。

## 存量迁移（幂等）

- 外观 slot：`subscription.<id>` / `pool.<id>` / `single.<id>`
  → `proxy.subscription.<id>` / `proxy.pool.<id>` /
  `proxy.single.<id>`；全部节点容器新 slot `proxy.allNodes`；
  节点条目卡 `node.<id>` 不变。`CardStyleConfig.fromJson` 加载时
  迁移（新键优先、旧键丢弃），未迁移的内存配置解析时回退旧 slot，
  已保存外观不丢失。首页/策略页同一出口卡用同一标准 slot。
- 折叠选择：旧页内键（订阅源 id、池 id、`single-<policyId>`）
  → 标准折叠键 `proxy.subscription:<id>` / `proxy.pool:<id>` /
  `proxy.single:<policyId>` / `proxy.allNodes`
  （`ProxyCardStandard.migrateExpandedKeys`，对自身输出再跑不变）。
  订阅/出口卡默认折叠，全部节点容器默认展开。
- 本次无新增设置项，故不涉及一键推荐/恢复推荐登记；折叠状态仍为
  页内状态（与迁移前一致），外观仍走既有卡样式系统。

## 边界

- 规则卡、节点卡等条目卡不套本规矩，只统一其所在容器。
  规则卡更正定版：拖拽把手在启用开关正下方同列对齐（把手
  样式/拖拽方式不变，不加长按拖拽）；展开操作段只留 ⋯
  圆钮，原底部操作（编辑规则）收进菜单不丢失。
- 全站 ⋯ 入口（规则卡操作段、场景卡、订阅卡头、节点行）
  统一共用 `SkyMoreActionsButton` 圆钮样式
  （`lib/ui/widgets/common_widgets.dart`），菜单项原样保留。
- 功能入口不重复不丢失：同一功能折叠时只在摘要主操作、展开时只在
  操作段（或内容段共享面板）出现。
