import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import 'card_style_picker.dart';
import 'card_system.dart';

/// 代理页标准卡（定版 2027-01-01，一种模板）:
///
/// The proxy page's segments — 订阅 / 出口池 / 单一 / 全部节点 —
/// all render through the one [SkyCardTemplate]: leading
/// identity + full, never-truncated title + at most four
/// summary fields (status stated once), 调色板+展开 on the
/// title row, the expanded 信息 / 内容 / 操作 sections
/// ([ProxyCardSections]) full width underneath, then the
/// switch layer when the card has a switch （收藏/把手/
/// 状态在主开关前面，其余开关跟后）, then the bottom
/// action bar （主操作 → 附加操作 → 移出与 「更多」). Both layers
/// run at most three equal cells per row, overflow
/// continuing right-to-left downwards, never into 「更多」;
/// nothing occupies space it does not have. The primary
/// action and the 「更多」 entry live in the bottom bar folded
/// and expanded alike, so callers must not repeat them in
/// the 操作 section.
///
/// The card shell (appearance from the card-style config,
/// global < scope < per-card slot; plain surface only when
/// no provider is mounted, isolated tests) and the left/right
/// [SkyCardTemplate.gap] (the resolved style's railGap,
/// slider-adjustable in the palette panel) are resolved
/// here, so every proxy card follows the same appearance
/// and spacing rules.
///
/// 存量迁移： per-card appearance slots used to be
/// `subscription.<id>` / `pool.<id>` / `single.<id>`; the
/// standard slots are `proxy.subscription.<id>` /
/// `proxy.pool.<id>` / `proxy.single.<id>` /
/// `proxy.allNodes`. [CardStyleConfig] migrates legacy slots
/// on load (and still resolves a legacy patch in memory), so
/// a saved appearance is never lost. Fold choices likewise
/// migrate from the legacy in-page sets (source ids, pool
/// ids, `single-<policyId>`) to standard fold keys via
/// [ProxyCardStandard.migrateExpandedKeys]; both migrations
/// are idempotent and the new key wins on conflict.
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

  /// Expanded-body section titles, identical on every proxy
  /// card: 信息 / 内容 / 操作.
  static const List<String> sectionTitles = <String>['信息', '内容', '操作'];

  /// Gap between the three expanded sections, and between a
  /// section title and its body — one scheme everywhere.
  static const double sectionGap = AppSpacing.md;
  static const double sectionTitleGap = AppSpacing.sm;

  /// Folded-summary field cap （摘要最多四字段）.
  static const int maxSummaryFields = 4;
}

/// One real field of the left-hand summary (at most four,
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
/// function rail （主操作 slot) folded and expanded alike —
/// the rail never moves on expand, so the 操作 section must
/// not carry a second copy of it.
class ProxyCardPrimaryAction {
  const ProxyCardPrimaryAction({
    required this.label,
    required this.icon,
    required this.onTap,
    this.enabled = true,
    this.busy = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  final bool enabled;

  /// Work in flight （更新中 / 测速中）: the button shows a
  /// spinner instead of [icon]; pair with [enabled] false.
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

/// The primary-action button for the function rail. One
/// look everywhere; keyed for finders.
Widget proxyPrimaryActionButton(
  BuildContext context,
  ProxyCardPrimaryAction action,
) {
  return FilledButton.icon(
    key: const ValueKey<String>('proxy-summary-primary-action'),
    onPressed: action.enabled ? action.onTap : null,
    icon: action.busy
        ? const SizedBox(
            width: 15,
            height: 15,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Icon(action.icon, size: 16),
    label: Text(context.tr(action.label)),
    style: FilledButton.styleFrom(
      minimumSize: const Size(0, SkyCardTemplate.railSlotMaxHeight),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s10),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
  );
}

/// Fold capsule （展开 / 收起 + chevron), one look. The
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
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Flexible(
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
                AnimatedRotation(
                  turns: expanded ? 0.5 : 0,
                  duration: AppMotion.effective(context, AppMotion.quick),
                  child: Icon(
                    Icons.keyboard_arrow_down,
                    size: 16,
                    color: context.palette.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Template head for shells that cannot be one template
/// card box (the all-nodes lazy sliver list): the same
/// [SkyCardTemplate] left-information / right-rail layout,
/// with the expanded sections following as slivers below.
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
    this.primaryAction,
    this.favoriteAction,
    this.statusControl,
    this.dragHandle,
    this.mainSwitch,
    this.switches = const <Widget>[],
    this.extraActions = const <Widget>[],
    this.removeAction,
    this.moreAction,
    this.gap,
    this.summaryFieldKeyPrefix = 'proxy-summary-field',
    @Deprecated('名称不截断（定版）; ignored') this.titleMaxLines,
    @Deprecated('展开胶囊由模板渲染; ignored') this.foldKey,
  });

  final String title;
  final bool expanded;
  final VoidCallback onToggle;
  final Widget? leading;

  /// Palette entry for the rail's first slot; the template
  /// adds the fold capsule beside it.
  final Widget? trailing;

  /// 属性行（标题下徽标行），透传模板；无属性传 null。
  final Widget? attributeRow;
  final List<ProxySummaryField> summaryFields;
  final ProxyCardPrimaryAction? primaryAction;
  final Widget? favoriteAction;
  final Widget? statusControl;
  final Widget? dragHandle;
  final Widget? mainSwitch;
  final List<Widget> switches;
  final List<Widget> extraActions;
  final Widget? removeAction;
  final Widget? moreAction;

  /// Left/right gap; null keeps the template default.
  final double? gap;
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
      // 展开隐藏摘要（同 ProxyStandardCard）；调用方的
      // 信息段接过这些字段，不重复也不丢失。
      summary: expanded
          ? const <Widget>[]
          : proxySummaryFieldWidgets(
              context,
              summaryFields,
              keyPrefix: summaryFieldKeyPrefix,
            ),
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
      gap: gap ?? CardCustomStyle.defaultRailGap,
    );
  }
}

/// Card title for the template's left column: full name,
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
/// the primary action and 「更多」 live in the function rail.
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
  });

  final int section;
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final String title = ProxyCardStandard.sectionTitles[section];
    return Text(
      context.tr(title),
      key: ValueKey<String>('$keyPrefix-$title'),
      style: AppText.of(context)
          .caption()
          .copyWith(fontWeight: FontWeight.w800, letterSpacing: 0.4),
    );
  }
}

/// One expanded section: standard title + gap. [section] is
/// 0 信息 / 1 内容 / 2 操作 (see
/// [ProxyCardStandard.sectionTitles]).
class ProxyCardSection extends StatelessWidget {
  const ProxyCardSection({
    super.key,
    required this.section,
    required this.child,
    this.keyPrefix = 'proxy-card-section',
  });

  final int section;
  final Widget child;
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        ProxyCardSectionTitle(section: section, keyPrefix: keyPrefix),
        const SizedBox(height: ProxyCardStandard.sectionTitleGap),
        child,
      ],
    );
  }
}

/// The expanded three-section body every proxy card shares:
/// 信息 / 内容 / 操作， same titles, same gaps, same order,
/// full width under the template head. The primary action
/// and the 「更多」 entry are not repeated here — they live in
/// the function rail, folded and expanded alike. A section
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
  });

  final Widget info;
  final Widget content;
  final Widget actions;
  final String keyPrefix;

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
                <Widget>[info, content].take(section.$1).any(
                    (Widget w) => w is! SizedBox))
              const SizedBox(height: ProxyCardStandard.sectionGap),
            ProxyCardSection(
                section: section.$1, keyPrefix: keyPrefix, child: section.$2),
          ],
      ],
    );
  }
}

/// One standard proxy card: appearance shell + the one
/// [SkyCardTemplate]. Left: [leading] identity, full
/// [title], at most four [summaryFields] folded; palette
/// entry for [slotId] + fold capsule on the title row.
/// Expanded, the summary hides and its fields move to the
/// top of 信息 instead of being said twice (callers whose
/// 信息 already carries them pass an empty summary when
/// expanded, like the subscription card). Below
/// the expanded 信息 / 内容 / 操作 sections (full width,
/// never repeating the primary action or the 「更多」 entry)
/// sits the switch layer when the card has a switch:
/// [favoriteAction] / [dragHandle] / [statusControl]
/// before [mainSwitch], then [switches] — at most three
/// per row, overflow right-to-left downwards. The
/// bottom bar ([primaryAction], [extraActions],
/// [removeAction], [headerExtra] as 「更多」) follows the same
/// three-per-row rule and overflow never enters 「更多」.
/// Each slot only when given, never occupying space
/// otherwise, and unmoved by expanding.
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
    this.gap,
    this.sectionKeyPrefix = 'proxy-card-section',
    this.summaryFieldKeyPrefix = 'proxy-summary-field',
    @Deprecated('「更多」 恒进功能区 moreAction; ignored')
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
  final ProxyCardPrimaryAction? primaryAction;

  /// 属性行：标题正下方的徽标行（模式/专属·共用/
  /// 格式等），透传模板；摘要不再重复这些属性。
  final Widget? attributeRow;
  final Widget info;
  final Widget content;
  final Widget actions;
  final Widget? leading;

  /// The 「更多」 more entry (rail's last slot, beside
  /// [removeAction]); the name is historical — it never
  /// enters the head row any more.
  final Widget? headerExtra;

  /// 收藏星标；有开关层时排在主开关前面，没有
  /// 开关时进底部操作条。
  final Widget? favoriteAction;

  /// 状态指示（选中勾等，不是开关）；位置同
  /// [favoriteAction]。状态只说一次 — summary
  /// fields and sections must not repeat it.
  final Widget? statusControl;

  /// 拖拽把手，e.g. a reorder listener；有开关层
  /// 时排在主开关前面，没有开关时进底部操作条。
  final Widget? dragHandle;

  /// 主开关，e.g. a subscription's enable switch:
  /// 摘要下方开关层主位（展开正下方），收藏/拖拽在它前面。
  final Widget? mainSwitch;

  /// 其余开关，跟在主开关后面，每排最多三个、
  /// 溢出右往左往下排。
  final List<Widget> switches;

  /// 底部附加操作，跟在主操作后面，每排最多
  /// 三个、溢出右往左往下排，不进 「更多」。
  final List<Widget> extraActions;

  /// 移出 entry (bottom bar, beside the 「更多」).
  final Widget? removeAction;

  /// Left/right gap override; null follows the resolved
  /// card style's railGap (palette-panel slider), or the
  /// template default without a card-style provider.
  final double? gap;
  final String sectionKeyPrefix;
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
      // 展开隐藏摘要：字段移进信息段顶部（见 child），
      // 不在卡头与信息段各说一遍。
      summary: expanded
          ? const <Widget>[]
          : proxySummaryFieldWidgets(
              context,
              summaryFields,
              keyPrefix: summaryFieldKeyPrefix,
            ),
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
      gap: gap ?? style?.railGap ?? CardCustomStyle.defaultRailGap,
      child: ProxyCardSections(
        // Expanded 信息 takes over the folded summary fields
        // (same widgets, info key prefix) so hiding the head
        // summary never loses a fact; [info] keeps only what
        // the summary did not say （当前延迟 / 详情…).
        info: expanded && summaryFields.isNotEmpty
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Wrap(
                    spacing: AppSpacing.md,
                    runSpacing: AppSpacing.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: proxySummaryFieldWidgets(
                      context,
                      summaryFields,
                      keyPrefix: '$sectionKeyPrefix-summary',
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  info,
                ],
              )
            : info,
        content: content,
        actions: actions,
        keyPrefix: sectionKeyPrefix,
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
