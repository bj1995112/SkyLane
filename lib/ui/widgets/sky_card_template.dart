import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import 'card_style.dart';

/// SkyLane 卡片标准模板（定版 2027-01-01）。
///
/// 一种模板：左边信息，右边功能区；没功能左边铺满。
/// 功能区顺序固定：调色板+展开、开关或星标、把手、主操作、移出与 ⋯。
/// 有什么放什么，没有不占位。展开功能区不动，内容在下面整宽。
/// 摘要最多四字段，状态只说一次，名称不截断。
/// 左右间距 [gap] 可拖动调节，高度自适应不裁切。
///
/// Colours and type come from the ambient [SkyPalette] /
/// [AppText] (inside a `SkyCard` that palette is already
/// remapped onto the card's own resolved colours, so the
/// template never strands app-palette text on a recoloured
/// card). The fold capsule matches `ProxyFoldCapsule`
/// (proxy_card_standard.dart) exactly — same surface, border,
/// caption and chevron — without importing it: that file
/// imports the card-style picker, which imports this
/// template for its rail-gap preview, so a direct import
/// would close an import cycle.
class SkyCardTemplate extends StatelessWidget {
  const SkyCardTemplate({
    super.key,
    required this.title,
    this.summary = const <Widget>[],
    this.leading,
    this.titleWidget,
    this.summaryWidget,
    this.palette,
    this.expanded,
    this.onExpansionChanged,
    this.statusControl,
    this.dragHandle,
    this.primaryAction,
    this.removeAction,
    this.moreAction,
    this.gap = CardCustomStyle.defaultRailGap,
    this.foldKey,
    this.hideSummaryWhenExpanded = false,
    this.child,
  });

  /// 左边标题，完整显示不截断。[titleWidget] 非空时改由它
  /// 渲染标题行（名称+徽标等真实字段），[title] 仍作语义名。
  final String title;

  /// 左边摘要字段，最多四个，状态只说一次。
  final List<Widget> summary;

  /// 左边信息前的身份件（图标块 / 地区块等），与信息同列
  /// 铺满，不进右边功能区、不改变功能区顺序。
  final Widget? leading;

  /// 标题行整行替换（名称+徽标行等真实字段）；为空时用
  /// [title] 文字渲染，名称不截断的规矩由调用方守住。
  final Widget? titleWidget;

  /// 摘要区整块替换（真实字段行）；为空时用 [summary]
  /// 的 Wrap 渲染。给了它就不再渲染 [summary]，状态仍
  /// 只说一次、字段仍最多四个，由调用方守住。
  final Widget? summaryWidget;

  /// 功能区一：调色板（单独设画布）。
  final Widget? palette;

  /// 功能区一：展开状态；null 表示不可展开，不占位。
  final bool? expanded;
  final ValueChanged<bool>? onExpansionChanged;

  /// 功能区二：开关或星标。
  final Widget? statusControl;

  /// 功能区三：拖拽把手。
  final Widget? dragHandle;

  /// 功能区四：主操作。多操作卡放展开操作段，这里留空。
  final Widget? primaryAction;

  /// 功能区五：移出（文字）与 ⋯，并排。
  final Widget? removeAction;
  final Widget? moreAction;

  /// 左右间距，调色板面板滑杆调节，8–32、默认 14
  /// （见 [CardCustomStyle.railGap]）。
  final double gap;

  /// 展开胶囊的键（测试定位/存量键复用）；为空用通用键。
  final Key? foldKey;

  /// 展开内容已含摘要字段时展开隐藏摘要，状态只说一次；
  /// 条目卡摘要与信息段已去重，保持常显（默认）。
  final bool hideSummaryWhenExpanded;

  /// 展开内容，整宽在下面；折叠时隐藏。
  final Widget? child;

  bool get _hasRail =>
      palette != null ||
      expanded != null ||
      statusControl != null ||
      dragHandle != null ||
      primaryAction != null ||
      removeAction != null ||
      moreAction != null;

  double get _gap => gap.isFinite
      ? gap.clamp(CardCustomStyle.minRailGap, CardCustomStyle.maxRailGap)
      : CardCustomStyle.defaultRailGap;

  @override
  Widget build(BuildContext context) {
    // In build, not the constructor: a const constructor
    // cannot assert on summary.length, and const use
    // (title-only cards) must stay available.
    assert(summary.length <= 4, '摘要最多四字段');
    final bool isExpanded = expanded ?? true;
    final Widget info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        titleWidget ??
            Text(
              title,
              softWrap: true,
              style: AppText.of(context)
                  .sectionTitle()
                  .copyWith(fontWeight: FontWeight.w700),
            ),
        if (summaryWidget != null &&
            !(hideSummaryWhenExpanded && isExpanded)) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          summaryWidget!,
        ] else if (summary.isNotEmpty &&
            !(hideSummaryWhenExpanded && isExpanded)) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          DefaultTextStyle(
            style: AppText.of(context).bodySmall(),
            child: IconTheme(
              data: IconThemeData(color: context.palette.textMuted, size: 18),
              child: Wrap(
                spacing: AppSpacing.s7,
                runSpacing: AppSpacing.s7,
                children: summary,
              ),
            ),
          ),
        ],
      ],
    );
    final List<Widget> railItems = <Widget>[
      if (palette != null || expanded != null)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (palette != null) Flexible(child: palette!),
            if (expanded != null)
              Flexible(
                child: _ExpandCapsule(
                  key: foldKey,
                  expanded: isExpanded,
                  onTap: onExpansionChanged == null
                      ? null
                      : () => onExpansionChanged!(!isExpanded),
                ),
              ),
          ],
        ),
      if (statusControl != null) statusControl!,
      if (dragHandle != null) dragHandle!,
      if (primaryAction != null) primaryAction!,
      if (removeAction != null || moreAction != null)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (removeAction != null) removeAction!,
            if (removeAction != null && moreAction != null)
              const SizedBox(width: AppSpacing.s9),
            if (moreAction != null) moreAction!,
          ],
        ),
    ];
    final Widget infoWithLeading = leading == null
        ? info
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              leading!,
              const SizedBox(width: AppSpacing.md),
              Expanded(child: info),
            ],
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            // Narrow card at large text: the rail would squeeze
            // the info into overflow; it drops to a right-aligned
            // wrap row under the info, order unchanged.
            final bool stackRail = _hasRail &&
                constraints.maxWidth < 380 &&
                MediaQuery.textScalerOf(context).scale(1) > 1.3;
            if (stackRail) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  infoWithLeading,
                  const SizedBox(height: AppSpacing.s9),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: AppSpacing.s9,
                    runSpacing: AppSpacing.s9,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: railItems,
                  ),
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(child: infoWithLeading),
                if (_hasRail) ...<Widget>[
                  SizedBox(width: _gap),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: railItems
                        .expand((Widget w) =>
                            <Widget>[w, const SizedBox(height: AppSpacing.s9)])
                        .toList()
                      ..removeLast(),
                  ),
                ],
              ],
            );
          },
        ),
        if (child != null && isExpanded) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          SizedBox(width: double.infinity, child: child),
        ],
      ],
    );
  }
}

/// 展开/收起胶囊：与 `ProxyFoldCapsule` 同一样式（见类注释
/// 为何不直接复用那个 widget）。
class _ExpandCapsule extends StatelessWidget {
  const _ExpandCapsule(
      {super.key, required this.expanded, required this.onTap});

  final bool expanded;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      expanded: expanded,
      child: Material(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: InkWell(
          key: const ValueKey<String>('sky-card-expand-capsule'),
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
