# CardSpec 模块化卡片（实验分支）

分支：`experiment/cardspec-modular`，基线主线 #176（656d95c，卡规矩最终版）。
本分支只验证效果，不合主线；合并前需与主线定版规矩逐条对齐。

## 做法

卡片只声明“我有什么”，模板按统一算法决定“放哪、放不下怎么办”：

- `lib/ui/widgets/sky_card_spec.dart`：`SkyCardSpec`（kind/标题/属性/
  switches/summary/actions/expansion）、`SkyCardRole`、
  `SkySummarySpec`（id 去重 + CardInfoField 白名单）、
  `SkyCardArrangement.resolve` 纯排布逻辑、`SkyCardSpecView`
  翻译成现有 `SkyCardTemplate` 槽位渲染。视觉与主线一致，
  差别只在入口层。
- 槽位顺序固定：标题行 → 属性行 → 开关层 → 摘要层 →
  展开区 → 底部操作。容量固定：开关同排 3、摘要 4、
  底部同排 3。角色排序固定：收藏/拖拽/状态紧贴主开关前，
  底部更多最右、其次移出、主操作、附加。
- 降级自动：无主开关时收藏/拖拽/状态并入底部；
  摘要超四或不在白名单移入展开明细；同 id 去重；
  底部只有一个真实操作时裁剪“更多”（“更多”是唯一
  操作时保留，避免编辑入口消失）。

## 已迁移（真机可见）

- 节点卡（`node_picker.dart` NodePickerRow）：协议/延迟/
  来源摘要、收藏、移出、更多改声明式。
- 规则卡（`strategy_page.dart`）：匹配/出口摘要、主开关、
  拖拽、更多改声明式。

其余卡仍走旧槽位入口（适配层保留），逐 kind 迁移、
golden 对比后再移除旧入口。

## 与主线定版的已知差异（拍板点）

1. 无主开关落点：本分支按模块化定义降级并入底部；
   主线定版为收藏/拖拽/状态进右列紧跟展开。二选一。
2. 摘要白名单沿用现有 `CardInfoField`/`CardKind.fields`，
   来源等无枚举字段靠 id 声明，未扩白名单。
3. “只剩一项裁剪更多”只在另有真实操作时裁剪；
   唯一操作就是“更多”时保留入口。

## 验证

- `test/sky_card_spec_test.dart`：角色排序、无主开关降级、
  摘要去重/封顶/溢出、更多裁剪、声明式渲染更多最右。
- 真机看：节点卡收藏位置、规则卡开关/拖拽/更多位置、
  展开不移位，与主线 #174 对比。
