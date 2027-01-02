import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import 'card_style_picker.dart';
import 'card_system.dart';
import 'scroll_card.dart';

/// 代理页标准卡（滚动卡定版 2027-01-02，一种模板）:
///
/// The proxy page's segments — 订阅 / 出口池 / 单一 /
/// 全部节点 — all render through the one
/// [SkyCardTemplate] 三区排布：标题左、调色板/展开右，
/// 属性与卡左边缘对齐满宽排，中区滚动屏整宽，
/// 下区历史/开关/更多同一行，摘要最多四事实、状态只说
/// 一次，「更多」
/// 最右下（规则见 [SkyCardTemplate]）。按钮只保留
/// 文字（调色板/展开图标、收藏/拖拽图标控件除外）。
/// 展开同规则：下区在展开内容下方，按钮同行横排、
/// 右往左；展开的 信息 / 内容 / 操作 sections
/// ([ProxyCardSections]) 整宽在文字流里，信息段不再
/// 重复摘要字段。The primary action and the 「更多」
/// entry live in the template slots folded and expanded
/// alike, so callers must not repeat them in the 操作
/// section.
///
/// The card shell (appearance from the card-style
/// config, global < scope < per-card slot; plain
/// surface only when no provider is mounted,
/// isolated tests) and the card settings (resolved
/// style's settings, same layering: 单张卡/卡类型/
/// 全部卡） are resolved here, so every proxy card
/// follows the same appearance and flow rules. 文字与
/// 开关的间距由模板定死，页面层不再传
/// railGap。infoLines/history 等由调用方透传（见
/// [ProxyStandardCard] 字段）。
///
/// 存量迁移： per-card appearance slots used to be
/// `subscription.<id>` / `pool.<id>` / `single.<id>`;
/// the standard slots are `proxy.subscription.<id>` /
/// `proxy.pool.<id>` / `proxy.single.<id>` /
/// `proxy.allNodes`. [CardStyleConfig] migrates
/// legacy slots on load (and still resolves a legacy
/// patch in memory), so a saved appearance is never
/// lost. Fold choices likewise migrate from the
/// legacy in-page sets (source ids, pool ids,
/// `single-<policyId>`) to standard fold keys via
/// [ProxyCardStandard.migrateExpandedKeys]; both
/// migrations are idempotent and the new key wins
/// on conflict.
enum ProxyCardKind {
  subscription,
  pool,
  single,
  allNodes;

  /// Card-style scope this kind resolves under.
  CardStyleScope get scope => switch (this) {
        ProxyCardKind.subscription => CardStyleScope.subscription,
        _ => CardStyleScope.proxy,
      };
}

abstract final class ProxyCardStandard {
  /// Standard per-card appearance slot id. [id] is the source
  /// / pool / policy id; the all-nodes container is one card.
  static String slotId(ProxyCardKind kind, [String id = '']) => switch (kind) {
        ProxyCardKind.subscription => 'proxy.subscription.$id',
        ProxyCardKind.pool => 'proxy.pool.$id',
        ProxyCardKind.single => 'proxy.single.$id',
        ProxyCardKind.allNodes => 'proxy.allNodes',
      };

  /// Pre-standard slot id for [kind] (what persisted configs
  /// from older builds carry); null for the all-nodes
  /// container, which had no card (hence no slot) before.
  static String? legacySlotId(ProxyCardKind kind, [String id = '']) =>
      switch (kind) {
        ProxyCardKind.subscription => 'subscription.$id',
        ProxyCardKind.pool => 'pool.$id',
        ProxyCardKind.single => 'single.$id',
        ProxyCardKind.allNodes => null,
      };

  /// Standard fold key for the page's expanded-card set.
  static String foldKey(ProxyCardKind kind, [String id = '']) =>
      'proxy.${kind.name}${id.isEmpty ? '' : ':$id'}';

  /// Migrates legacy expanded choices to standard fold keys:
  /// subscription source ids, pool ids and `single-<policyId>`
  /// group keys. Already-standard keys pass through, so
  /// running this on its own output changes nothing.
  static Set<String> migrateExpandedKeys({
    Iterable<String> legacySourceIds = const <String>[],
    Iterable<String> legacyGroupIds = const <String>[],
    Iterable<String> standardKeys = const <String>[],
  }) {
    final Set<String> result = <String>{};
    for (final String key in standardKeys) {
      if (key.startsWith('proxy.')) result.add(key);
    }
    for (final String id in legacySourceIds) {
      if (id.isNotEmpty) {
        result.add(foldKey(ProxyCardKind.subscription, id));
      }
    }
    for (final String id in legacyGroupIds) {
      if (id.isEmpty) continue;
      if (id.startsWith('single-')) {
        result.add(
          foldKey(ProxyCardKind.single, id.substring('single-'.length)),
        );
      } else if (id.startsWith('proxy.')) {
        result.add(id);
      } else {
        result.add(foldKey(ProxyCardKind.pool, id));
      }
    }
    return result;
  }

  /// Expanded-body section titles: 信息 / 内容 / 操作 by
  /// default; 出口池卡传 [poolSectionTitles]（信息 / 池设置 /
  /// 引用与管理，滚动卡规则第 7 节）.
  static const List<String> sectionTitles = <String>['信息', '内容', '操作'];
  static const List<String> poolSectionTitles = <String>[
    '信息',
    '池设置',
    '引用与管理',
  ];

  /// Gap between the three expanded sections, and between a
  /// section title and its body — one scheme everywhere.
  static const double sectionGap = AppSpacing.md;
  static const double sectionTitleGap = AppSpacing.sm;

  /// Folded-summary field cap （摘要最多四字段）.
  static const int maxSummaryFields = 4;
}

/// One real field of the summary text flow (at most four,
/// status stated once). [label] names the field （状态 /
/// 对象 / …) and keys its widget; [child] renders it (chips,
/// a count capsule, plain text…). [value] is the plain-text
/// form used when no [child] is given.
class ProxySummaryField {
  const ProxySummaryField({required this.label, this.value, this.child});

  final String label;
  final String? value;
  final Widget? child;
}

/// The one primary action, rendered in the template's
/// primary slot folded and expanded alike — expanding
/// flows it from the expand position down, so the 操作
/// section must not carry a second copy of it. 按钮只
/// 保留文字：没有图标字段。
class ProxyCardPrimaryAction {
  const ProxyCardPrimaryAction({
    required this.label,
    required this.onTap,
    this.enabled = true,
    this.busy = false,
  });

  final String label;
  final VoidCallback? onTap;
  final bool enabled;

  /// Work in flight （更新中 / 测速中）: the label carries
  /// the busy fact (plus an ellipsis); pair with
  /// [enabled] false.
  final bool busy;
}

/// Summary fields as template summary widgets: deduped
/// by label (first occurrence wins — 摘要去重，同一事实
/// 只说一次）, then at most
/// [ProxyCardStandard.maxSummaryFields], each keyed
/// `$keyPrefix-<label>` so finders keep working. A field
/// with a [ProxySummaryField.child] renders that child
/// verbatim (its chip/capsule already names itself); a
/// plain field renders label + value.
List<Widget> proxySummaryFieldWidgets(
  BuildContext context,
  List<ProxySummaryField> fields, {
  String keyPrefix = 'proxy-summary-field',
}) {
  final Set<String> seen = <String>{};
  final List<ProxySummaryField> deduped = <ProxySummaryField>[
    for (final ProxySummaryField field in fields)
      if (seen.add(field.label)) field,
  ];
  return <Widget>[
    for (final ProxySummaryField field
        in deduped.take(ProxyCardStandard.maxSummaryFields))
      KeyedSubtree(
        key: ValueKey<String>('$keyPrefix-${field.label}'),
        child: field.child ??
            Text.rich(
              TextSpan(
                children: <InlineSpan>[
                  TextSpan(
                    text: '${field.label} ',
                    style: AppText.of(context).caption(),
                  ),
                  TextSpan(
                    text: field.value ?? '',
                    style: AppText.of(context)
                        .bodySmall()
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
      ),
  ];
}

/// The primary-action button. One look everywhere;
/// keyed for finders. 按钮只展示文字（滚动卡定版）：
/// busy 时文字后带省略号表示进行中。
Widget proxyPrimaryActionButton(
  BuildContext context,
  ProxyCardPrimaryAction action,
) {
  return FilledButton(
    key: const ValueKey<String>('proxy-summary-primary-action'),
    onPressed: action.enabled ? action.onTap : null,
    child: Text('${context.tr(action.label)}${action.busy ? '…' : ''}'),
    style: FilledButton.styleFrom(
      minimumSize: const Size(0, SkyCardTemplate.railSlotMaxHeight),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s10),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
  );
}

/// Fold capsule （展开 / 收起，纯文字无图标）, one look. The
/// template renders its own identical capsule; this stays
/// for surfaces that fold without a template card
/// （策略页 sections).
class ProxyFoldCapsule extends StatelessWidget {
  const ProxyFoldCapsule({
    super.key,
    required this.expanded,
    required this.onTap,
  });

  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      expanded: expanded,
      child: Material(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: Container(
            constraints: const BoxConstraints(
                minHeight: SkyCardTemplate.expandCapsuleHeight),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xxs,
            ),
            decoration: BoxDecoration(
              border: Border.all(color: context.palette.border),
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Text(
              expanded
                  ? context.pick('收起', 'Collapse')
                  : context.pick('展开', 'Expand'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.of(context)
                  .caption()
                  .copyWith(fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ),
    );
  }
}

/// Template head for shells that cannot be one template
/// card box (the all-nodes lazy sliver list): the same
/// [SkyCardTemplate] 三区 layout, with the expanded
/// sections following as slivers below.
/// Thin wrapper — all layout rules live in the template.
class ProxyStandardCardHeader extends StatelessWidget {
  const ProxyStandardCardHeader({
    super.key,
    required this.title,
    required this.expanded,
    required this.onToggle,
    this.leading,
    this.trailing,
    this.attributeRow,
    this.summaryFields = const <ProxySummaryField>[],
    this.infoLines,
    this.scrollSettings,
    this.hiddenControls,
    this.controlOrder,
    this.historyEntries,
    this.onHistoryTap,
    this.onClearHistory,
    this.primaryAction,
    this.favoriteAction,
    this.statusControl,
    this.dragHandle,
    this.mainSwitch,
    this.switches = const <Widget>[],
    this.extraActions = const <Widget>[],
    this.removeAction,
    this.moreAction,
    this.summaryFieldKeyPrefix = 'proxy-summary-field',
    @Deprecated('名称不截断（定版）; ignored') this.titleMaxLines,
    @Deprecated('展开胶囊由模板渲染; ignored') this.foldKey,
  });

  final String title;
  final bool expanded;
  final VoidCallback onToggle;
  final Widget? leading;

  /// Palette entry beside the title; the template adds
  /// the fold capsule beside it （标题左、调色板/展开右）.
  final Widget? trailing;

  /// 属性行（标题下徽标行），透传模板；无属性传 null。
  final Widget? attributeRow;
  final List<ProxySummaryField> summaryFields;

  /// 信息行，透传模板（优先于 [summaryFields] 退化
  /// 生成的行，不受四字段上限）。
  final List<ScrollInfoLine>? infoLines;

  /// 卡片设置，透传模板；null 取 scope/默认。
  final ScrollCardSettings? scrollSettings;

  /// 取消展示的控件 id，透传模板（覆盖 settings）。
  final Set<String>? hiddenControls;

  /// 控件定序，透传模板（覆盖 settings）。
  final List<String>? controlOrder;

  /// 历史条目，透传模板；null 取 scope。
  final List<ScrollCardHistoryEntry>? historyEntries;
  final ValueChanged<ScrollCardHistoryEntry>? onHistoryTap;
  final VoidCallback? onClearHistory;
  final ProxyCardPrimaryAction? primaryAction;
  final Widget? favoriteAction;
  final Widget? statusControl;
  final Widget? dragHandle;
  final Widget? mainSwitch;
  final List<Widget> switches;
  final List<Widget> extraActions;
  final Widget? removeAction;
  final Widget? moreAction;
  final String summaryFieldKeyPrefix;
  final int? titleMaxLines;
  final Key? foldKey;

  @override
  Widget build(BuildContext context) {
    return SkyCardTemplate(
      title: title,
      titleWidget: _proxyTitleWidget(context, title, onToggle),
      leading: leading,
      attributeRow: attributeRow,
      // 中区信息：摘要字段展开保留（信息段只放调用方
      // info，不重复这些字段）。
      summary: proxySummaryFieldWidgets(
        context,
        summaryFields,
        keyPrefix: summaryFieldKeyPrefix,
      ),
      infoLines: infoLines,
      scrollSettings: scrollSettings,
      hiddenControls: hiddenControls,
      controlOrder: controlOrder,
      historyEntries: historyEntries,
      onHistoryTap: onHistoryTap,
      onClearHistory: onClearHistory,
      palette: trailing,
      expanded: expanded,
      onExpansionChanged: (_) => onToggle(),
      favoriteAction: favoriteAction,
      statusControl: statusControl,
      dragHandle: dragHandle,
      mainSwitch: mainSwitch,
      switches: switches,
      primaryAction: primaryAction == null
          ? null
          : proxyPrimaryActionButton(context, primaryAction!),
      extraActions: extraActions,
      removeAction: removeAction,
      moreAction: moreAction,
    );
  }
}

/// Card title for the template's top zone: full name,
/// never truncated, tapping it folds/unfolds like the
/// capsule (the capsule stays the visible affordance).
Widget _proxyTitleWidget(
  BuildContext context,
  String title,
  VoidCallback onToggle,
) {
  return InkWell(
    onTap: onToggle,
    child: Text(
      title,
      softWrap: true,
      overflow: TextOverflow.visible,
      style: AppText.of(context).sectionTitle().copyWith(
            fontSize: AppType.subtitle,
            fontWeight: FontWeight.w700,
          ),
    ),
  );
}

/// Retired folded-summary shell, now a thin wrapper: the
/// summary fields (plus the primary / 「更多」 entries when given)
/// as one wrap of widgets. New code passes summary fields
/// to [ProxyStandardCard] / [SkyCardTemplate] instead, where
/// the primary action and 「更多」 live in the template slots.
@Deprecated('改用 ProxyStandardCard / SkyCardTemplate 的 summary')
class ProxyCollapsedSummary extends StatelessWidget {
  const ProxyCollapsedSummary({
    super.key,
    required this.fields,
    this.primaryAction,
    this.moreAction,
    this.fieldKeyPrefix = 'proxy-summary-field',
  }) : assert(
          fields.length <= ProxyCardStandard.maxSummaryFields,
          'summary is capped at four real fields',
        );

  final List<ProxySummaryField> fields;
  final ProxyCardPrimaryAction? primaryAction;
  final Widget? moreAction;
  final String fieldKeyPrefix;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppSpacing.md,
      runSpacing: AppSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        ...proxySummaryFieldWidgets(
          context,
          fields,
          keyPrefix: fieldKeyPrefix,
        ),
        if (primaryAction != null)
          proxyPrimaryActionButton(context, primaryAction!),
        if (moreAction != null) moreAction!,
      ],
    );
  }
}

/// Standard section title alone, for shells whose section
/// body is a sliver list (the all-nodes container keeps its
/// lazy node rows; the title/gap scheme stays identical).
class ProxyCardSectionTitle extends StatelessWidget {
  const ProxyCardSectionTitle({
    super.key,
    required this.section,
    this.keyPrefix = 'proxy-card-section',
    this.titles = ProxyCardStandard.sectionTitles,
  });

  final int section;
  final String keyPrefix;
  final List<String> titles;

  @override
  Widget build(BuildContext context) {
    final String title = titles[section];
    return Text(
      context.tr(title),
      key: ValueKey<String>('$keyPrefix-$title'),
      style: AppText.of(context)
          .caption()
          .copyWith(fontWeight: FontWeight.w800, letterSpacing: 0.4),
    );
  }
}

/// One expanded section. [section] is 0 信息 / 1 内容 /
/// 2 操作 (see [ProxyCardStandard.sectionTitles]).
/// 展开外壳骨架（定版）：信息全部保留，只删段标题和
/// 废话说明；段标题长内容保留、短内容删
/// ([showTitle] false 时只剩内容本身）。
class ProxyCardSection extends StatelessWidget {
  const ProxyCardSection({
    super.key,
    required this.section,
    required this.child,
    this.keyPrefix = 'proxy-card-section',
    this.titles = ProxyCardStandard.sectionTitles,
    this.showTitle = true,
  });

  final int section;
  final Widget child;
  final String keyPrefix;
  final List<String> titles;
  final bool showTitle;

  @override
  Widget build(BuildContext context) {
    if (!showTitle) return child;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        ProxyCardSectionTitle(
            section: section, keyPrefix: keyPrefix, titles: titles),
        const SizedBox(height: ProxyCardStandard.sectionTitleGap),
        child,
      ],
    );
  }
}

/// The expanded three-section body every proxy card shares:
/// 信息 / 内容 / 操作， same titles, same gaps, same order,
/// full width in the expanded text flow. The primary action
/// and the 「更多」 entry are not repeated here — they live in
/// the template slots, folded and expanded alike. A section
/// with nothing real to show still renders its title with
/// an honest empty line rather than silently vanishing, so
/// the structure reads identically on every card.
class ProxyCardSections extends StatelessWidget {
  const ProxyCardSections({
    super.key,
    required this.info,
    required this.content,
    required this.actions,
    this.keyPrefix = 'proxy-card-section',
    this.titles = ProxyCardStandard.sectionTitles,
    this.showTitles = true,
  });

  final Widget info;
  final Widget content;
  final Widget actions;
  final String keyPrefix;
  final List<String> titles;
  final bool showTitles;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (final (int, Widget) section in <(int, Widget)>[
          (0, info),
          (1, content),
          (2, actions),
        ])
          if (section.$2 is! SizedBox) ...<Widget>[
            if (section.$1 > 0 &&
                <Widget>[info, content]
                    .take(section.$1)
                    .any((Widget w) => w is! SizedBox))
              const SizedBox(height: ProxyCardStandard.sectionGap),
            ProxyCardSection(
                section: section.$1,
                keyPrefix: keyPrefix,
                titles: titles,
                showTitle: showTitles,
                child: section.$2),
          ],
      ],
    );
  }
}

/// One standard proxy card: appearance shell + the one
/// [SkyCardTemplate] 三区排版. 下区横排开关/控件，
/// 再排左侧文字：[leading] identity + full [title]
/// 左，palette entry for [slotId] + fold capsule 右，
/// 属性行紧接标题满排换行，摘要（[infoLines] 优先，
/// 否则 [summaryFields]）最多四事实、状态一次，文字
/// 滚动屏整宽。展开的 信息 / 内容 / 操作
/// sections 整宽接在文字流后，never repeating the
/// primary action or the 「更多」 entry；展开按钮从
/// 展开内容下方下区同行横排，
/// 「更多」([headerExtra]) 最右下。[favoriteAction] /
/// [dragHandle] / [statusControl] / [mainSwitch] /
/// [switches] / [extraActions] / [primaryAction] /
/// [removeAction] 都是模板槽位，[hiddenControls] 可
/// 取消任一展示、[controlOrder] 定序（规则见
/// [SkyCardTemplate]）。Each slot only when given,
/// never occupying space otherwise, and switches never
/// move with the text.
class ProxyStandardCard extends StatelessWidget {
  const ProxyStandardCard({
    super.key,
    required this.kind,
    required this.slotId,
    required this.slotLabel,
    required this.title,
    required this.expanded,
    required this.onToggle,
    required this.summaryFields,
    required this.info,
    required this.content,
    required this.actions,
    this.infoLines,
    this.scrollSettings,
    this.hiddenControls,
    this.controlOrder,
    this.historyEntries,
    this.onHistoryTap,
    this.onClearHistory,
    this.primaryAction,
    this.leading,
    this.attributeRow,
    this.headerExtra,
    this.favoriteAction,
    this.statusControl,
    this.dragHandle,
    this.mainSwitch,
    this.switches = const <Widget>[],
    this.extraActions = const <Widget>[],
    this.removeAction,
    this.sectionKeyPrefix = 'proxy-card-section',
    this.sectionTitles = ProxyCardStandard.sectionTitles,
    this.showSectionTitles = true,
    this.summaryFieldKeyPrefix = 'proxy-summary-field',
    @Deprecated('「更多」 恒进模板 moreAction 槽位（最右下）; ignored')
    this.summaryRightColumn = false,
    @Deprecated('名称不截断（定版）; ignored') this.titleMaxLines,
    @Deprecated('展开胶囊由模板渲染; ignored') this.foldKey,
  }) : assert(
          summaryFields.length <= ProxyCardStandard.maxSummaryFields,
          'summary is capped at four real fields',
        );

  final ProxyCardKind kind;
  final String slotId;
  final String slotLabel;
  final String title;
  final bool expanded;
  final VoidCallback onToggle;
  final List<ProxySummaryField> summaryFields;

  /// 信息行，透传模板（优先于 [summaryFields] 退化
  /// 生成的行，不受四字段上限）。
  final List<ScrollInfoLine>? infoLines;

  /// 卡片设置覆盖；null 时取解析后卡样式的
  /// scrollSettings（单张卡/卡类型/全部卡分层），
  /// 无样式 provider 时取 scope/默认。
  final ScrollCardSettings? scrollSettings;

  /// 取消展示的控件 id，透传模板（覆盖 settings）。
  final Set<String>? hiddenControls;

  /// 控件定序，透传模板（覆盖 settings）。
  final List<String>? controlOrder;

  /// 历史条目，透传模板；null 取 scope。
  final List<ScrollCardHistoryEntry>? historyEntries;
  final ValueChanged<ScrollCardHistoryEntry>? onHistoryTap;
  final VoidCallback? onClearHistory;
  final ProxyCardPrimaryAction? primaryAction;

  /// 属性行：标题正下方的徽标行（模式/专属·共用/
  /// 格式等），透传模板；摘要不再重复这些属性。
  final Widget? attributeRow;
  final Widget info;
  final Widget content;
  final Widget actions;
  final Widget? leading;

  /// The 「更多」 more entry （最右下）; the name is
  /// historical.
  final Widget? headerExtra;

  /// 收藏星标（图标控件），右侧开关区。
  final Widget? favoriteAction;

  /// 状态指示（选中勾等，不是开关），右侧开关区。
  /// 状态只说一次 — summary fields and sections
  /// must not repeat it.
  final Widget? statusControl;

  /// 拖拽把手（图标控件），e.g. a reorder listener，
  /// 右侧开关区。
  final Widget? dragHandle;

  /// 主开关，e.g. a subscription's enable switch，
  /// 下区横排、序列第一紧挨更多。
  final Widget? mainSwitch;

  /// 其余开关，下区横排，与 [extraActions] 同属
  /// 'extra' 组。
  final List<Widget> switches;

  /// 附加操作（只文字），下区横排。
  final List<Widget> extraActions;

  /// 移出 entry （下区同行横排，紧贴「更多」左边）.
  final Widget? removeAction;
  final String sectionKeyPrefix;
  final List<String> sectionTitles;

  /// 段标题长内容保留、短内容删（展开外壳骨架）.
  final bool showSectionTitles;
  final String summaryFieldKeyPrefix;
  final bool summaryRightColumn;
  final int? titleMaxLines;
  final Key? foldKey;

  @override
  Widget build(BuildContext context) {
    final bool hasProvider = context.hasCardStyleProvider;
    final ResolvedCardStyle? style = hasProvider
        ? context.resolvedCardStyle(scope: kind.scope, slotId: slotId)
        : null;
    final Widget inner = SkyCardTemplate(
      title: title,
      titleWidget: _proxyTitleWidget(context, title, onToggle),
      leading: leading,
      attributeRow: attributeRow,
      // 中区信息：摘要展开保留；信息段不再重复摘要
      // 字段（见 child）。
      summary: proxySummaryFieldWidgets(
        context,
        summaryFields,
        keyPrefix: summaryFieldKeyPrefix,
      ),
      infoLines: infoLines,
      scrollSettings: scrollSettings ?? style?.custom.scrollSettings,
      hiddenControls: hiddenControls,
      controlOrder: controlOrder,
      historyEntries: historyEntries,
      onHistoryTap: onHistoryTap,
      onClearHistory: onClearHistory,
      // No provider (isolated tests): no palette entry, and
      // the slot occupies nothing.
      palette: hasProvider
          ? CardStyleEntryButton(
              slotId: slotId,
              slotLabel: slotLabel,
              scope: kind.scope,
              compact: true,
            )
          : null,
      expanded: expanded,
      onExpansionChanged: (_) => onToggle(),
      favoriteAction: favoriteAction,
      statusControl: statusControl,
      dragHandle: dragHandle,
      mainSwitch: mainSwitch,
      switches: switches,
      primaryAction: primaryAction == null
          ? null
          : proxyPrimaryActionButton(context, primaryAction!),
      extraActions: extraActions,
      removeAction: removeAction,
      moreAction: headerExtra,
      child: ProxyCardSections(
        // 摘要字段在文字流里全显，信息段只放调用方
        // info，不重复说一遍。
        info: info,
        content: content,
        actions: actions,
        keyPrefix: sectionKeyPrefix,
        titles: sectionTitles,
        showTitles: showSectionTitles,
      ),
    );
    if (style != null) {
      return SkyCard(
        style: style,
        ignoreFixedHeight: true,
        contentPadding: const EdgeInsets.all(AppSpacing.cardPadding),
        child: inner,
      );
    }
    // No provider (isolated tests): same structure on the
    // plain surface.
    return Container(
      padding: const EdgeInsets.all(AppSpacing.cardPadding),
      decoration: BoxDecoration(
        color: context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: context.palette.border),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: context.palette.shadowColor,
            blurRadius: 24,
            offset: const Offset(0, 8),
            spreadRadius: -14,
          ),
        ],
      ),
      child: inner,
    );
  }
}
