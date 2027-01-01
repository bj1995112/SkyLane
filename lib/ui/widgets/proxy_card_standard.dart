import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import 'card_style_picker.dart';
import 'card_system.dart';

/// 代理页标准卡（一壳、一头、三问四字段、一钮、不重复）:
///
/// The proxy page's three segments — 订阅 / 出口 / 全部节点 —
/// share one card standard, the same shell rule the home
/// block cards follow:
///
///  * one shell: [SkyCard] appearance from the card-style
///    config (global < scope < per-card slot), plain surface
///    only when no provider is mounted (isolated tests);
///  * one head: title on the left (key names never ellipsize
///    away), palette entry + optional extra control + fold
///    capsule on the right, folded or expanded;
///  * folded summary answers 状态 / 对象 / 能做什么 with at
///    most four real fields ([ProxySummaryField]) and at
///    most one primary action at its right end, which hides
///    while expanded (the expanded 操作 section owns it);
///  * expanded body is always three sections in one order
///    with one title/spacing scheme ([ProxyCardSections]):
///    信息 / 内容 / 操作. Member lists （出口池成员 / 全部节点）
///    and the shared pool panel live in 内容 verbatim — entry
///    node cards themselves keep their own rules, only the
///    container is standardised.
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

  /// Folded-summary field cap （三问四字段）.
  static const int maxSummaryFields = 4;
}

/// One real field of a folded summary. [label] names the
/// field （状态 / 对象 / …); [child] renders it (chips, a
/// count capsule, plain text…). [value] is the plain-text
/// form used when no [child] is given.
class ProxySummaryField {
  const ProxySummaryField({required this.label, this.value, this.child});

  final String label;
  final String? value;
  final Widget? child;
}

/// The one primary action at the folded summary's right end.
/// Hidden while expanded; the 操作 section carries the same
/// entry there, so it is never duplicated on screen.
class ProxyCardPrimaryAction {
  const ProxyCardPrimaryAction({
    required this.label,
    required this.icon,
    required this.onTap,
    this.enabled = true,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  final bool enabled;
}

/// Fold capsule shared by the standard head (and the
/// all-nodes sliver shell): 展开 / 收起 + chevron, one look.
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
            constraints: const BoxConstraints(minHeight: 36),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.s10,
              vertical: AppSpacing.xs,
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
                    size: 18,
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

/// The standard head, for shells that cannot be a [SkyCard]
/// box (the all-nodes lazy sliver list): leading identity +
/// title on the left, palette + extra + fold capsule right.
/// Tapping the title toggles the fold.
class ProxyStandardCardHeader extends StatelessWidget {
  const ProxyStandardCardHeader({
    super.key,
    required this.title,
    required this.expanded,
    required this.onToggle,
    this.leading,
    this.trailing,
    this.titleMaxLines,
    this.foldKey,
  });

  final String title;
  final bool expanded;
  final VoidCallback onToggle;
  final Widget? leading;

  /// Palette entry (and any extra control) before the fold
  /// capsule; the capsule itself is always last (rightmost).
  final Widget? trailing;
  final int? titleMaxLines;
  final Key? foldKey;

  @override
  Widget build(BuildContext context) {
    final Widget titleRow = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (leading != null) ...<Widget>[
          leading!,
          const SizedBox(width: AppSpacing.md),
        ],
        Expanded(
          child: InkWell(
            onTap: onToggle,
            child: Text(
              title,
              maxLines: titleMaxLines,
              softWrap: true,
              overflow: titleMaxLines == null
                  ? TextOverflow.visible
                  : TextOverflow.ellipsis,
              style: AppText.of(context).sectionTitle().copyWith(
                    fontSize: AppType.subtitle,
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
        ),
      ],
    );
    final Widget controls = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (trailing != null) trailing!,
        const SizedBox(width: AppSpacing.sm),
        ProxyFoldCapsule(
          key: foldKey,
          expanded: expanded,
          onTap: onToggle,
        ),
      ],
    );
    // Proxy titles are real names (long subscription / pool
    // names), not short block labels: a long name on a
    // phone-width card moves the palette + fold controls to
    // their own right-aligned row under the title instead of
    // squeezing the name into a stub. Short titles and wider
    // cards keep one head row: title left, palette + fold
    // capsule right.
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (constraints.maxWidth < 380 &&
            (title.runes.length > 14 ||
                MediaQuery.textScalerOf(context).scale(1) > 1.3)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              titleRow,
              const SizedBox(height: AppSpacing.xs),
              Align(alignment: Alignment.centerRight, child: controls),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(child: titleRow),
            controls,
          ],
        );
      },
    );
  }
}

/// Folded summary: at most [ProxyCardStandard.maxSummaryFields]
/// real fields plus at most one primary action at the right
/// end. Fields stack in reading order; the action never
/// squeezes them (it wraps below only when truly out of room
/// is avoided by giving fields the flexible width).
class ProxyCollapsedSummary extends StatelessWidget {
  const ProxyCollapsedSummary({
    super.key,
    required this.fields,
    this.primaryAction,
    this.fieldKeyPrefix = 'proxy-summary-field',
  }) : assert(
         fields.length <= ProxyCardStandard.maxSummaryFields,
         'folded summary is capped at four real fields',
       );

  final List<ProxySummaryField> fields;
  final ProxyCardPrimaryAction? primaryAction;
  final String fieldKeyPrefix;

  @override
  Widget build(BuildContext context) {
    final List<ProxySummaryField> shown = fields
        .take(ProxyCardStandard.maxSummaryFields)
        .toList();
    // Fields wrap in reading order (short fields share a
    // line, a long current-node name takes its own), so a
    // folded card stays compact in a list.
    final Widget fieldColumn = Wrap(
      spacing: AppSpacing.md,
      runSpacing: AppSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        for (int i = 0; i < shown.length; i++)
          KeyedSubtree(
            key: ValueKey<String>('$fieldKeyPrefix-${shown[i].label}'),
            child:
                shown[i].child ??
                Text.rich(
                  TextSpan(
                    children: <InlineSpan>[
                      TextSpan(
                        text: '${shown[i].label} ',
                        style: AppText.of(context).caption(),
                      ),
                      TextSpan(
                        text: shown[i].value ?? '',
                        style: AppText.of(context)
                            .bodySmall()
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
          ),
      ],
    );
    final ProxyCardPrimaryAction? action = primaryAction;
    if (action == null) return fieldColumn;
    final Widget button = FilledButton.icon(
      key: const ValueKey<String>('proxy-summary-primary-action'),
      onPressed: action.enabled ? action.onTap : null,
      icon: Icon(action.icon, size: 16),
      label: Text(context.tr(action.label)),
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s10),
      ),
    );
    // Same stacking rule as the standard head: on a narrow
    // card at large text scale the action label alone can
    // claim the whole row, squeezing the fields to nothing
    // (and overflowing by the gap). The fields then take the
    // full width and the one action drops to its own
    // right-aligned row under them, still a single button.
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (constraints.maxWidth < 380 &&
            MediaQuery.textScalerOf(context).scale(1) > 1.3) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              fieldColumn,
              const SizedBox(height: AppSpacing.sm),
              Align(alignment: Alignment.centerRight, child: button),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: <Widget>[
            Expanded(child: fieldColumn),
            const SizedBox(width: AppSpacing.sm),
            button,
          ],
        );
      },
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
/// 信息 / 内容 / 操作， same titles, same gaps, same order.
/// A section with nothing real to show still renders its
/// title with [emptyText] rather than silently vanishing, so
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
        ProxyCardSection(section: 0, keyPrefix: keyPrefix, child: info),
        const SizedBox(height: ProxyCardStandard.sectionGap),
        ProxyCardSection(section: 1, keyPrefix: keyPrefix, child: content),
        const SizedBox(height: ProxyCardStandard.sectionGap),
        ProxyCardSection(section: 2, keyPrefix: keyPrefix, child: actions),
      ],
    );
  }
}

/// One standard proxy card: shell + head + folded summary /
/// expanded three sections. The palette entry for [slotId]
/// sits in the head's trailing row (hidden without a
/// card-style provider, like everywhere else); [headerExtra]
/// is the ⋯ more entry, which never enters the head — it
/// lives in the operation area (subscription C版 right
/// column), never duplicated.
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
    this.headerExtra,
    this.summaryRightColumn = false,
    this.titleMaxLines,
    this.foldKey,
    this.sectionKeyPrefix = 'proxy-card-section',
    this.summaryFieldKeyPrefix = 'proxy-summary-field',
  });

  final ProxyCardKind kind;
  final String slotId;
  final String slotLabel;
  final String title;
  final bool expanded;
  final VoidCallback onToggle;
  final List<ProxySummaryField> summaryFields;
  final ProxyCardPrimaryAction? primaryAction;
  final Widget info;
  final Widget content;
  final Widget actions;
  final Widget? leading;
  final Widget? headerExtra;

  /// C版右列（订阅卡）：主操作在上、[headerExtra]（⋯）在
  /// 其正下方右下角，成一列贴卡右端，折叠展开都在；卡头
  /// 只留调色板+展开胶囊。展开时主操作进操作段，右列上位
  /// 留空、⋯ 位置不变，不重复。
  final bool summaryRightColumn;
  final int? titleMaxLines;
  final Key? foldKey;
  final String sectionKeyPrefix;
  final String summaryFieldKeyPrefix;

  @override
  Widget build(BuildContext context) {
    final Widget palette = CardStyleEntryButton(
      slotId: slotId,
      slotLabel: slotLabel,
      scope: kind.scope,
      compact: true,
    );
    // Narrow + large text: the right column would squeeze
    // the summary fields into overflow; fall back to the
    // summary-row primary action (which stacks at 2x).
    final bool rightColumn = summaryRightColumn &&
        primaryAction != null &&
        MediaQuery.textScalerOf(context).scale(1) <= 1.3;
    // ⋯ never enters the head (final card rule): trailing is
    // palette only; the more entry sits in the right column,
    // or right-aligned under the body at large text scales.
    final Widget trailing = palette;
    final Widget summary = ProxyCollapsedSummary(
      fields: summaryFields,
      primaryAction: rightColumn ? null : primaryAction,
      fieldKeyPrefix: summaryFieldKeyPrefix,
    );
    final Widget body = ProxyCardSections(
      info: info,
      content: content,
      actions: actions,
      keyPrefix: sectionKeyPrefix,
    );
    // One head in both modes: the standard header (title
    // left, palette + fold capsule right, stacking
    // under a long name on phone widths) over the folded
    // summary or the expanded sections — so the primary
    // action and the 操作 entry for the same function are
    // never on screen together.
    final Widget mainColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        ProxyStandardCardHeader(
          title: title,
          expanded: expanded,
          onToggle: onToggle,
          leading: leading,
          trailing: trailing,
          titleMaxLines: titleMaxLines,
          foldKey: foldKey,
        ),
        SizedBox(height: expanded ? AppSpacing.md : AppSpacing.sm),
        if (expanded) body else summary,
        if (summaryRightColumn && !rightColumn && headerExtra != null)
          Align(alignment: Alignment.centerRight, child: headerExtra),
      ],
    );
    final Widget inner = rightColumn
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(child: mainColumn),
              const SizedBox(width: AppSpacing.sm),
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  if (expanded)
                    const SizedBox(height: 36)
                  else
                    FilledButton.icon(
                    key: const ValueKey<String>(
                        'proxy-summary-primary-action'),
                    onPressed:
                        primaryAction!.enabled ? primaryAction!.onTap : null,
                    icon: Icon(primaryAction!.icon, size: 14),
                    label: Text(context.tr(primaryAction!.label)),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.xs),
                    ),
                  ),
                  if (headerExtra != null) ...<Widget>[
                    const SizedBox(height: AppSpacing.xs),
                    headerExtra!,
                  ],
                ],
              ),
            ],
          )
        : mainColumn;
    if (context.hasCardStyleProvider) {
      return SkyCard(
        style: context.resolvedCardStyle(scope: kind.scope, slotId: slotId),
        ignoreFixedHeight: true,
        contentPadding: const EdgeInsets.all(AppSpacing.cardPadding),
        child: inner,
      );
    }
    // No provider (isolated tests): same structure on the
    // plain surface, palette hidden by its own rule.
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
