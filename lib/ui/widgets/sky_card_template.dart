import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import 'card_style.dart';

/// SkyLane 卡片标准模板（F 版定版 2027-01-01，
/// 2027-01-01 晚规矩更新：三列换行 + 开关层）。
///
/// 一种模板：标题行只留标题 + 调色板 + 展开/收起
/// （展开胶囊保留文字），摘要整宽在标题下面，
/// 展开内容整宽在摘要下面。展开内容下面是中间
/// 开关层（有主开关/其余开关时才渲染）：收藏、
/// 拖拽、状态指示都在主开关前面，其余开关跟在
/// 主开关后面；没有开关的卡，收藏/拖拽/状态
/// 不单独占一层，仍进底部操作条。底部操作条
/// 始终在卡底：主操作、附加操作、移出、⋯
/// 顺序固定。开关层与操作条同一排版规矩：
/// 一排最多三个等宽格排满，溢出继续右往左
/// 下一排（蛇形续排，第三排再左往右），末排
/// 不满留空格不拉宽；溢出不进 ⋯ 更多菜单。
/// 三个以内少则均分整宽；一层什么都没有时
/// 不渲染、不占位。全站卡片都套这一模板。
/// 摘要最多四字段，状态只说一次，名称不截断
/// （标题行给标题留出调色板/展开之外的全部宽度，
/// 长标题换行，不挤控件也不被控件挤没）。
/// 标题与调色板/展开的间距 [gap] 可拖动调节，
/// 高度自适应不裁切。
///
/// 紧凑化：操作条每槽高度上限 [railSlotMaxHeight]
/// （随系统字号放大），展开胶囊 [expandCapsuleHeight]
/// 高；调用方传进来的 44 高星标/开关/把手/⋯ 在槽内
/// 收紧，图标与文字本身不裁。槽内内容居中，宽于
/// 槽宽时等比缩小到槽宽（不溢出、不折行撑高）。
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
  /// 操作槽的高度上限：标题行的调色板/展开与底部条的
  /// 开关/星标/把手/主操作/移出/⋯ 都收进这一高，
  /// 不被大按钮撑高。随系统字号等比放大（见 build），
  /// 大字不裁文字。
  static const double railSlotMaxHeight = 32;

  /// 标题行调色板与展开胶囊之间的横间距。
  static const double railSpacing = AppSpacing.xs;

  /// 底部操作条与上方内容（摘要/展开内容/标题行）
  /// 之间的竖间距；无操作时连条带间距一起不占位。
  static const double actionBarTopGap = AppSpacing.sm;

  /// 开关层与底部操作条每排最多几个等宽格；溢出
  /// 右往左续排下一行，不进 ⋯ 更多菜单。
  static const int maxPerRow = 3;

  /// 同一层内排与排之间的竖间距。
  static const double layerRowGap = AppSpacing.xs;

  /// 展开/收起胶囊高（调色板 compact 钮同高并排）。
  static const double expandCapsuleHeight = 28;

  /// 标题行给标题留的最小宽（随系统字号放大、封顶
  /// 卡宽 45%，见 build 与 _RenderTitleRowHead）：
  /// 窄屏大字号英文下调色板+展开胶囊的自然宽会吃光
  /// 整行，标题被挤到 0 宽且控件行溢出；这时展开
  /// 胶囊文字先省略收缩（调色板图标不缩），标题
  /// 至少留这一宽换行，不截断也不被挤没。
  static const double titleMinWidth = 72;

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
    this.favoriteAction,
    this.statusControl,
    this.dragHandle,
    this.mainSwitch,
    this.switches = const <Widget>[],
    this.primaryAction,
    this.extraActions = const <Widget>[],
    this.removeAction,
    this.moreAction,
    this.gap = CardCustomStyle.defaultRailGap,
    this.foldKey,
    this.hideSummaryWhenExpanded = false,
    this.child,
  });

  /// 标题行标题，完整显示不截断。[titleWidget] 非空时改由它
  /// 渲染标题行（名称+徽标等真实字段），[title] 仍作语义名。
  final String title;

  /// 摘要字段，最多四个，状态只说一次；标题下面整宽一行。
  final List<Widget> summary;

  /// 标题前的身份件（图标块 / 地区块等），在标题行内，
  /// 不进操作条、不改变操作顺序。
  final Widget? leading;

  /// 标题行整行替换（名称+徽标行等真实字段）；为空时用
  /// [title] 文字渲染，名称不截断的规矩由调用方守住。
  final Widget? titleWidget;

  /// 摘要区整块替换（真实字段行）；为空时用 [summary]
  /// 的 Wrap 渲染。给了它就不再渲染 [summary]，状态仍
  /// 只说一次、字段仍最多四个，由调用方守住。
  final Widget? summaryWidget;

  /// 标题行：调色板（单独设画布）。
  final Widget? palette;

  /// 标题行：展开状态；null 表示不可展开，不占位。
  final bool? expanded;
  final ValueChanged<bool>? onExpansionChanged;

  /// 收藏（星标）。有开关层时排在主开关前面；
  /// 没有开关时进底部操作条第一槽。
  final Widget? favoriteAction;

  /// 状态指示（选中勾/已指定等，不是开关）。
  /// 有开关层时排在主开关前面；没有开关时进
  /// 底部操作条。主开关请用 [mainSwitch]。
  final Widget? statusControl;

  /// 拖拽把手。有开关层时排在主开关前面；
  /// 没有开关时进底部操作条。
  final Widget? dragHandle;

  /// 主开关：展开内容下方的中间开关层主位，
  /// 收藏/拖拽/状态都在它前面。
  final Widget? mainSwitch;

  /// 其余开关：跟在主开关后面，开关层每排最多
  /// 三个、溢出右往左往下排。
  final List<Widget> switches;

  /// 底部操作条主操作。多操作卡的其余操作放
  /// [extraActions] 往下排，不进 ⋯ 更多菜单。
  final Widget? primaryAction;

  /// 底部附加操作：跟在主操作后面、移出/⋯ 前面，
  /// 每排最多三个、溢出右往左往下排。
  final List<Widget> extraActions;

  /// 底部操作条末尾：移出（文字）与 ⋯，各占一槽等宽。
  final Widget? removeAction;
  final Widget? moreAction;

  /// 标题与调色板/展开之间的最小间距，调色板面板滑杆
  /// 调节，8–32、默认 14（见 [CardCustomStyle.railGap]）。
  final double gap;

  /// 展开胶囊的键（测试定位/存量键复用）；为空用通用键。
  final Key? foldKey;

  /// 展开内容已含摘要字段时展开隐藏摘要，状态只说一次；
  /// 条目卡摘要与信息段已去重，保持常显（默认）。
  final bool hideSummaryWhenExpanded;

  /// 展开内容，整宽在摘要下面、开关层与底部
  /// 操作条上面；折叠时隐藏（开关层/操作条仍在）。
  final Widget? child;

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
    final Widget titleRow = titleWidget ??
        Text(
          title,
          softWrap: true,
          style: AppText.of(context)
              .sectionTitle()
              .copyWith(fontWeight: FontWeight.w700),
        );
    final Widget titleWithLeading = leading == null
        ? titleRow
        : Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              leading!,
              const SizedBox(width: AppSpacing.md),
              Flexible(child: titleRow),
            ],
          );
    final bool showSummary = !(hideSummaryWhenExpanded && isExpanded) &&
        (summaryWidget != null || summary.isNotEmpty);
    final Widget? summaryContent = !showSummary
        ? null
        : summaryWidget ??
            DefaultTextStyle(
              style: AppText.of(context).bodySmall(),
              child: IconTheme(
                data: IconThemeData(color: context.palette.textMuted, size: 18),
                child: Wrap(
                  spacing: AppSpacing.s7,
                  runSpacing: AppSpacing.xs,
                  children: summary,
                ),
              ),
            );
    // Every slot is height-capped so a 44-tall star / switch /
    // handle / ⋯ handed in by a page cannot stretch its row;
    // the cap grows with the text scale so large-text labels
    // are never clipped.
    final double textScale =
        MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6);
    final double slotCap = railSlotMaxHeight * textScale;
    final double titleMin = titleMinWidth * textScale;
    Widget capSlot(Widget slot) => ConstrainedBox(
          constraints: BoxConstraints(maxHeight: slotCap),
          child: slot,
        );
    // Title row, left to right: 标题 → 调色板 → 展开/收起.
    // Nothing else lives on the title row.
    final List<Widget> titleControls = <Widget>[
      if (palette != null) capSlot(palette!),
      if (expanded != null)
        // Flexible so the capsule (its label already
        // ellipsizes) is the part that shrinks when the
        // title-row head caps the controls' width to
        // leave the title its minimum; the palette icon
        // beside it keeps its full tap target.
        Flexible(
          child: capSlot(_ExpandCapsule(
            key: foldKey,
            expanded: isExpanded,
            onTap: onExpansionChanged == null
                ? null
                : () => onExpansionChanged!(!isExpanded),
          )),
        ),
    ];
    // 中间开关层 only exists when the card really has a
    // switch: 收藏 → 拖拽 → 状态 → 主开关 → 其余开关，
    // below the expanded content, above the bottom bar.
    // Without a switch, 收藏/拖拽/状态 stay in the bottom
    // bar instead of taking a layer of their own, so
    // switch-less cards (nodes, home cards) keep their
    // height. Bottom bar order: （收藏 → 状态 → 拖拽 when
    // there is no switch layer) → 主操作 → 附加操作 →
    // 移出 → ⋯. Absent slots take no space.
    final bool hasSwitchLayer = mainSwitch != null || switches.isNotEmpty;
    final List<Widget> switchItems = <Widget>[
      if (hasSwitchLayer && favoriteAction != null) favoriteAction!,
      if (hasSwitchLayer && dragHandle != null) dragHandle!,
      if (hasSwitchLayer && statusControl != null) statusControl!,
      if (mainSwitch != null) mainSwitch!,
      ...switches,
    ];
    final List<Widget> actions = <Widget>[
      if (!hasSwitchLayer && favoriteAction != null) favoriteAction!,
      if (!hasSwitchLayer && statusControl != null) statusControl!,
      if (!hasSwitchLayer && dragHandle != null) dragHandle!,
      if (primaryAction != null) primaryAction!,
      ...extraActions,
      if (removeAction != null) removeAction!,
      if (moreAction != null) moreAction!,
    ];
    // One layer （开关层 or 操作条）: at most [maxPerRow]
    // equal cells per row. Three or fewer split the full
    // width evenly (the old bar geometry); more than
    // three use a fixed three-column grid and overflow
    // continues right-to-left on the next row (snake:
    // row 1 L→R, row 2 R→L, row 3 L→R …), a short last
    // row leaving its empty cells blank instead of
    // stretching. Overflow never collapses into ⋯.
    Widget layer(Key key, List<Widget> items) {
      Widget cell(Widget? item) => Expanded(
            child: item == null
                ? const SizedBox.shrink()
                : Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: capSlot(item),
                    ),
                  ),
          );
      if (items.length <= maxPerRow) {
        return Row(
          key: key,
          children: <Widget>[for (final Widget item in items) cell(item)],
        );
      }
      final List<Widget> rows = <Widget>[];
      for (int start = 0, row = 0;
          start < items.length;
          start += maxPerRow, row++) {
        final List<Widget?> visual = List<Widget?>.filled(maxPerRow, null);
        for (int i = 0; i < maxPerRow && start + i < items.length; i++) {
          // Odd rows run right-to-left: the first overflow
          // item lands under the last cell of the row above.
          visual[row.isEven ? i : maxPerRow - 1 - i] = items[start + i];
        }
        if (row > 0) rows.add(const SizedBox(height: layerRowGap));
        rows.add(Row(
          children: <Widget>[for (final Widget? item in visual) cell(item)],
        ));
      }
      return Column(
        key: key,
        mainAxisSize: MainAxisSize.min,
        children: rows,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _TitleRowHead(
          gap: _gap,
          titleMinWidth: titleMin,
          title: titleWithLeading,
          controls: titleControls.isEmpty
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    for (int i = 0; i < titleControls.length; i++) ...<Widget>[
                      if (i > 0) const SizedBox(width: railSpacing),
                      titleControls[i],
                    ],
                  ],
                ),
        ),
        if (summaryContent != null) ...<Widget>[
          const SizedBox(height: AppSpacing.s6),
          SizedBox(width: double.infinity, child: summaryContent),
        ],
        if (child != null && isExpanded) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          SizedBox(width: double.infinity, child: child),
        ],
        // 开关层 below the expanded content (or below the
        // summary when folded); no switches, no layer.
        if (switchItems.isNotEmpty) ...<Widget>[
          const SizedBox(height: actionBarTopGap),
          layer(const ValueKey<String>('sky-card-switch-layer'), switchItems),
        ],
        // No actions, no bar and no gap: nothing placeholders.
        if (actions.isNotEmpty) ...<Widget>[
          const SizedBox(height: actionBarTopGap),
          layer(const ValueKey<String>('sky-card-action-bar'), actions),
        ],
      ],
    );
  }
}

/// F 版标题行：标题在左、调色板+展开在右同行。标题拿到
/// 控件与间距之外的全部宽度（宽松约束，自然宽不被拉满），
/// 长标题在这一宽度内换行，控件不下移；标题短时控件贴
/// 右边缘。两者竖直居中对齐。控件自然宽大到会把标题
/// 挤没时（窄屏大字号英文胶囊），控件宽封顶为卡宽减
/// 间距减标题最小宽，展开胶囊在封顶内省略收缩，控件
/// 行不溢出、标题不被挤到 0 宽。
class _TitleRowHead extends MultiChildRenderObjectWidget {
  _TitleRowHead({
    required this.gap,
    required this.titleMinWidth,
    required Widget title,
    required Widget? controls,
  }) : super(children: <Widget>[title, if (controls != null) controls]);

  final double gap;
  final double titleMinWidth;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTitleRowHead(gap: gap, titleMinWidth: titleMinWidth);

  @override
  void updateRenderObject(
      BuildContext context, _RenderTitleRowHead renderObject) {
    renderObject.gap = gap;
    renderObject.titleMinWidth = titleMinWidth;
  }
}

class _HeadParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderTitleRowHead extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _HeadParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _HeadParentData> {
  _RenderTitleRowHead({required double gap, required double titleMinWidth})
      : _gap = gap,
        _titleMinWidth = titleMinWidth;

  double _gap;
  double get gap => _gap;
  set gap(double value) {
    if (_gap == value) return;
    _gap = value;
    markNeedsLayout();
  }

  double _titleMinWidth;
  double get titleMinWidth => _titleMinWidth;
  set titleMinWidth(double value) {
    if (_titleMinWidth == value) return;
    _titleMinWidth = value;
    markNeedsLayout();
  }

  /// Widest the controls may be: everything except the
  /// gap and the title's reserved minimum (itself capped
  /// at 45% of the row so a very narrow card still leaves
  /// the controls a usable share). Unbounded rows keep
  /// the controls at natural width.
  double _controlsMaxWidth(double maxWidth) {
    if (!maxWidth.isFinite) return maxWidth;
    final double reserve =
        _titleMinWidth < maxWidth * 0.45 ? _titleMinWidth : maxWidth * 0.45;
    final double cap = maxWidth - _gap - reserve;
    return cap > 0 ? cap : 0;
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _HeadParentData) {
      child.parentData = _HeadParentData();
    }
  }

  RenderBox get _title => firstChild!;
  RenderBox? get _controls => childAfter(_title);

  double _titleMaxWidth(double maxWidth, Size? controlsSize) {
    if (!maxWidth.isFinite || controlsSize == null) return maxWidth;
    final double available = maxWidth - _gap - controlsSize.width;
    return available > 0 ? available : 0;
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final double maxWidth = constraints.maxWidth;
    final RenderBox? controls = _controls;
    final Size? controlsSize = controls
        ?.getDryLayout(BoxConstraints(maxWidth: _controlsMaxWidth(maxWidth)));
    final Size titleSize = _title.getDryLayout(
        BoxConstraints(maxWidth: _titleMaxWidth(maxWidth, controlsSize)));
    final double height =
        controlsSize == null || titleSize.height >= controlsSize.height
            ? titleSize.height
            : controlsSize.height;
    final double width = maxWidth.isFinite
        ? maxWidth
        : titleSize.width +
            (controlsSize == null ? 0 : _gap + controlsSize.width);
    return constraints.constrain(Size(width, height));
  }

  @override
  void performLayout() {
    final double maxWidth = constraints.maxWidth;
    final RenderBox title = _title;
    final RenderBox? controls = _controls;
    controls?.layout(BoxConstraints(maxWidth: _controlsMaxWidth(maxWidth)),
        parentUsesSize: true);
    title.layout(
        BoxConstraints(maxWidth: _titleMaxWidth(maxWidth, controls?.size)),
        parentUsesSize: true);
    final double height =
        controls == null || title.size.height >= controls.size.height
            ? title.size.height
            : controls.size.height;
    final double width = maxWidth.isFinite
        ? maxWidth
        : title.size.width +
            (controls == null ? 0 : _gap + controls.size.width);
    (title.parentData! as _HeadParentData).offset =
        Offset(0, (height - title.size.height) / 2);
    if (controls != null) {
      (controls.parentData! as _HeadParentData).offset = Offset(
          width - controls.size.width, (height - controls.size.height) / 2);
    }
    size = constraints.constrain(Size(width, height));
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    final RenderBox? controls = _controls;
    final double titleWidth = _title.getMaxIntrinsicWidth(height);
    if (controls == null) return titleWidth;
    return titleWidth + _gap + controls.getMaxIntrinsicWidth(height);
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    final RenderBox? controls = _controls;
    final double titleWidth = _title.getMinIntrinsicWidth(height);
    if (controls == null) return titleWidth;
    return titleWidth + _gap + controls.getMinIntrinsicWidth(height);
  }

  @override
  double computeMaxIntrinsicHeight(double width) =>
      computeDryLayout(BoxConstraints(maxWidth: width)).height;

  @override
  double computeMinIntrinsicHeight(double width) =>
      computeMaxIntrinsicHeight(width);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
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
