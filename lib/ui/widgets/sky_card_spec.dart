import 'package:flutter/material.dart';

import 'card_style.dart';
import 'sky_card_template.dart';

/// 模块化卡片声明层（实验分支 experiment/cardspec-modular）。
///
/// 卡片只声明“我有什么”：[SkyCardSpec] 报事实与角色，
/// 不报位置。模板按统一算法决定放哪、放不下怎么办：
/// 槽位顺序、容量（开关同排 3 / 摘要 4 / 底部同排 3）、
/// 角色排序、溢出去向、降级路径都归这里，卡片作者
/// 不需要记“更多最右、其次移出、主操作”。
///
/// 排布算法（声明 + 算法）：
/// 1. 标题行：标题左，调色板 + 展开右（模板固定）。
/// 2. 属性行：attributes 非空才渲染，空则不占位。
/// 3. 开关层：switches 按角色排序（收藏/拖拽/状态
///    紧贴主开关前 → 主开关 → 其余开关），右对齐，
///    同排最多三个、溢出另起一排（模板执行）。
/// 4. 摘要层：summary 按 id 去重、按白名单过滤，
///    最多四字段占左列；超出的移入展开明细，
///    不截断、不拼接。
/// 5. 展开区：整宽左对齐，不包住开关层；摘要溢出
///    字段排在展开内容前面。
/// 6. 底部操作：actions 按角色排序（更多最右 →
///    移出 → 主操作 → 附加），从右往左、每排最多
///    三个、溢出续排，不收入“更多”（模板执行）。
///
/// 降级（模板自动处理，调用方不操心）：
/// - 无主开关：收藏/拖拽/状态不单独占开关层，
///   自动并入底部操作条，仍按底部规则排。
///   注意：这与主线定版“无主开关收藏进右列紧跟
///   展开”口径不同，本分支按模块化定义原文实施，
///   供真机对比后拍板，合并前必须二选一统一。
/// - 缺项：同排后续控件顶齐，折叠/展开两态的
///   控件集合与顺序不变（模板执行）。
/// - 只剩一项：底部只有一个非“更多”操作时自动
///   裁剪“更多”；“更多”是唯一操作时保留它
///   （否则编辑入口消失），与定版“只剩一项提
///   底部去掉更多”在该情形下结果一致地保留入口。
/// - 摘要超四：多余字段移入展开明细。
/// - 重复状态：同 id 摘要字段只保留第一个。
///
/// 边界：卡片不可自定义槽位顺序、不可把控件塞进
/// 任意 Row、不可绕过容量、不可自定间距。确需破例，
/// 先扩 [SkyCardSpec] 与规矩文档，再改模板。
enum SkyCardRole {
  favorite,
  drag,
  status,
  main,
  extraSwitch,
  more,
  remove,
  primary,
  extra,
}

/// 一个带角色的控件。卡片只说它是什么角色，
/// 排到哪一层、哪一排由模板算。
class SkyControlSpec {
  const SkyControlSpec({required this.role, required this.widget});

  final SkyCardRole role;
  final Widget widget;
}

/// 一个摘要字段。[id] 是事实身份（去重与计数用，
/// 一字段一件事）；[field] 给了就按 [CardKind]
/// 白名单校验，不在白名单的移入展开明细。
class SkySummarySpec {
  const SkySummarySpec({required this.id, required this.widget, this.field});

  final String id;
  final CardInfoField? field;
  final Widget widget;
}

/// 卡片声明。没有位置、间距、对齐、每排几个——
/// 那些归模板。
class SkyCardSpec {
  const SkyCardSpec({
    required this.kind,
    required this.title,
    this.leading,
    this.titleWidget,
    this.attributes = const <Widget>[],
    this.switches = const <SkyControlSpec>[],
    this.summary = const <SkySummarySpec>[],
    this.actions = const <SkyControlSpec>[],
    this.palette,
    this.expanded,
    this.onExpansionChanged,
    this.gap,
    this.foldKey,
    this.hideSummaryWhenExpanded = false,
    this.expansion,
  });

  final CardKind kind;
  final String title;
  final Widget? leading;
  final Widget? titleWidget;
  final List<Widget> attributes;
  final List<SkyControlSpec> switches;
  final List<SkySummarySpec> summary;
  final List<SkyControlSpec> actions;
  final Widget? palette;
  final bool? expanded;
  final ValueChanged<bool>? onExpansionChanged;
  final double? gap;
  final Key? foldKey;
  final bool hideSummaryWhenExpanded;
  final Widget? expansion;
}

/// 排布结果：纯逻辑，可单测。控件仍是声明时的
/// widget，顺序与落点已按角色算好。
class SkyCardArrangement {
  const SkyCardArrangement({
    required this.switchLayer,
    required this.bottom,
    required this.summary,
    required this.summaryOverflow,
    required this.trimmedMore,
    required this.degradedNoMain,
  });

  /// 开关层控件（角色序：收藏/拖拽/状态/主/其余）。
  final List<SkyControlSpec> switchLayer;

  /// 底部操作（角色序：更多/移出/主操作/附加，
  /// 含无主开关时降级并入的收藏/拖拽/状态）。
  final List<SkyControlSpec> bottom;

  /// 留在摘要层的字段（≤4）。
  final List<SkySummarySpec> summary;

  /// 移入展开明细的字段（超四 / 不在白名单）。
  final List<SkySummarySpec> summaryOverflow;

  final bool trimmedMore;
  final bool degradedNoMain;

  static const Map<SkyCardRole, int> _switchOrder = <SkyCardRole, int>{
    SkyCardRole.favorite: 0,
    SkyCardRole.drag: 1,
    SkyCardRole.status: 2,
    SkyCardRole.main: 3,
    SkyCardRole.extraSwitch: 4,
  };

  static const Map<SkyCardRole, int> _bottomOrder = <SkyCardRole, int>{
    SkyCardRole.more: 0,
    SkyCardRole.remove: 1,
    SkyCardRole.primary: 2,
    SkyCardRole.extra: 3,
    // 降级并入的开关层角色排在附加之后。
    SkyCardRole.favorite: 4,
    SkyCardRole.drag: 5,
    SkyCardRole.status: 6,
    SkyCardRole.extraSwitch: 7,
    SkyCardRole.main: 8,
  };

  static List<SkyControlSpec> _sorted(
    List<SkyControlSpec> items,
    Map<SkyCardRole, int> order,
  ) {
    final List<(int, SkyControlSpec)> indexed = <(int, SkyControlSpec)>[
      for (int i = 0; i < items.length; i++) (i, items[i]),
    ];
    indexed.sort(((int, SkyControlSpec) a, (int, SkyControlSpec) b) {
      final int byRole = (order[a.$2.role] ?? 99).compareTo(
        order[b.$2.role] ?? 99,
      );
      return byRole != 0 ? byRole : a.$1.compareTo(b.$1);
    });
    return <SkyControlSpec>[
      for (final (int, SkyControlSpec) e in indexed) e.$2,
    ];
  }

  static SkyCardArrangement resolve(SkyCardSpec spec) {
    final bool hasMain = spec.switches.any(
      (SkyControlSpec c) => c.role == SkyCardRole.main,
    );
    final List<SkyControlSpec> switchLayer;
    final List<SkyControlSpec> bottomPool = <SkyControlSpec>[...spec.actions];
    if (hasMain) {
      switchLayer = _sorted(spec.switches, _switchOrder);
    } else {
      // 无主开关降级：开关层不单独占位，全部并入底部。
      switchLayer = const <SkyControlSpec>[];
      bottomPool.addAll(spec.switches);
    }
    List<SkyControlSpec> bottom = _sorted(bottomPool, _bottomOrder);
    bool trimmedMore = false;
    // 只剩一项裁剪“更多”：仅当底部真实操作只有主操作
    // （降级并入的收藏/拖拽/状态不算，移出与附加在场
    // 时“更多”仍是入口，不裁）。
    final bool onlyPrimary =
        bottom.any((SkyControlSpec c) => c.role == SkyCardRole.primary) &&
            !bottom.any((SkyControlSpec c) =>
                c.role == SkyCardRole.remove ||
                c.role == SkyCardRole.extra);
    if (onlyPrimary &&
        bottom.any((SkyControlSpec c) => c.role == SkyCardRole.more)) {
      bottom = bottom
          .where((SkyControlSpec c) => c.role != SkyCardRole.more)
          .toList();
      trimmedMore = true;
    }

    final Set<String> seen = <String>{};
    final List<SkySummarySpec> kept = <SkySummarySpec>[];
    final List<SkySummarySpec> overflow = <SkySummarySpec>[];
    for (final SkySummarySpec field in spec.summary) {
      if (!seen.add(field.id)) continue; // 重复状态只说一次
      final bool whitelisted =
          field.field == null || spec.kind.fields.contains(field.field);
      if (whitelisted && kept.length < SkyCardTemplate.maxSummaryFields) {
        kept.add(field);
      } else {
        overflow.add(field);
      }
    }

    return SkyCardArrangement(
      switchLayer: switchLayer,
      bottom: bottom,
      summary: kept,
      summaryOverflow: overflow,
      trimmedMore: trimmedMore,
      degradedNoMain: !hasMain && spec.switches.isNotEmpty,
    );
  }
}

/// 按 [SkyCardSpec] 渲染：排布算完后翻译成现有
/// [SkyCardTemplate] 槽位，视觉与主线一致，
/// 差别只在入口层（声明 vs 拼槽位）。
class SkyCardSpecView extends StatelessWidget {
  const SkyCardSpecView({super.key, required this.spec});

  final SkyCardSpec spec;

  @override
  Widget build(BuildContext context) {
    final SkyCardArrangement a = SkyCardArrangement.resolve(spec);

    Widget? firstOf(List<SkyControlSpec> items, SkyCardRole role) {
      for (final SkyControlSpec c in items) {
        if (c.role == role) return c.widget;
      }
      return null;
    }

    List<Widget> restOf(List<SkyControlSpec> items, Set<SkyCardRole> roles) =>
        <Widget>[
          for (final SkyControlSpec c in items)
            if (roles.contains(c.role)) c.widget,
        ];

    final Widget? expansion =
        (a.summaryOverflow.isEmpty && spec.expansion == null)
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (final SkySummarySpec f in a.summaryOverflow) f.widget,
              if (spec.expansion != null) spec.expansion!,
            ],
          );

    return SkyCardTemplate(
      title: spec.title,
      leading: spec.leading,
      titleWidget: spec.titleWidget,
      attributeRow: spec.attributes.isEmpty
          ? null
          : Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: spec.attributes,
            ),
      summary: <Widget>[for (final SkySummarySpec f in a.summary) f.widget],
      palette: spec.palette,
      expanded: spec.expanded,
      onExpansionChanged: spec.onExpansionChanged,
      favoriteAction: firstOf(a.switchLayer, SkyCardRole.favorite),
      dragHandle: firstOf(a.switchLayer, SkyCardRole.drag),
      statusControl: firstOf(a.switchLayer, SkyCardRole.status),
      mainSwitch: firstOf(a.switchLayer, SkyCardRole.main),
      switches: restOf(a.switchLayer, <SkyCardRole>{SkyCardRole.extraSwitch}),
      moreAction: firstOf(a.bottom, SkyCardRole.more),
      removeAction: firstOf(a.bottom, SkyCardRole.remove),
      primaryAction: firstOf(a.bottom, SkyCardRole.primary),
      extraActions: restOf(a.bottom, <SkyCardRole>{
        SkyCardRole.extra,
        SkyCardRole.favorite,
        SkyCardRole.drag,
        SkyCardRole.status,
        SkyCardRole.extraSwitch,
      }),
      gap: spec.gap ?? CardCustomStyle.defaultRailGap,
      foldKey: spec.foldKey,
      hideSummaryWhenExpanded: spec.hideSummaryWhenExpanded,
      child: expansion,
    );
  }
}
