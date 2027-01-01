import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import 'card_style.dart';

/// SkyLane 卡片标准模板（定版 2027-01-01，
/// 2027-01-01 晚规矩更新：属性行 + 右锚操作）。
///
/// 一种模板，自上而下：标题行只留标题 + 调色板 +
/// 展开/收起（展开胶囊保留文字）；标题下属性行
/// （徽标/芯片等属性，没有属性的卡不渲染、不占位）；
/// 摘要整宽在属性行下面，最多四字段、去重、状态
/// 只说一次；展开内容整宽在摘要下面。展开内容
/// 下面是中间开关层（有主开关/其余开关时才渲染，
/// 在摘要正下方、展开内容上面，展开不移位）：
/// 靠右紧贴排（不做等宽三格），主开关在展开正下方
/// （最右），收藏/拖拽以固定间距紧贴它前面，其余
/// 开关右往左续排下一排，每排最多三个，只有两个
/// 也靠右紧贴不均分。没有开关
/// 的卡不设中间层，收藏/状态/拖拽进底部操作。
/// 底部操作靠右紧贴排（不做等宽格），按优先级从
/// 最右下往左分配：「更多」最右下，其次移出、主操作，
/// 再附加操作/收藏/状态/拖拽，排满续上一排仍右往左；
/// 只有两个也靠右紧贴，不均分、不拉宽。
/// 一层什么都没有时不渲染、不占位。全站卡片都
/// 套这一模板。名称不截断（标题行给标题留出
/// 调色板/展开之外的全部宽度，长标题换行，不挤
/// 控件也不被控件挤没）。标题与调色板/展开的
/// 间距 [gap] 可拖动调节，高度自适应不裁切。
///
/// 定版间距（2027-01-01 晚补齐，不随卡片拉伸改变）：
/// 右侧控件之间左右 [controlSpacing]=8、上下
/// [layerRowGap]=10，边距用卡自带内边距不再叠加；
/// 左侧文字与右侧控件最小距离 [gap] 可调 8–32
/// 默认 14，文字不进控件之间、超出换行/下移；
/// 缺项不留空位、后面自动顶上，只剩一个靠最右；
/// 同层控件同高对齐，展开不改变右侧顺序与位置，
/// 展开内容整宽、底部操作沉底。
///
/// 紧凑化：操作槽高度上限 [railSlotMaxHeight]
/// （随系统字号放大），展开胶囊 [expandCapsuleHeight]
/// 高；调用方传进来的 44 高按钮/星标/开关/把手
/// 在槽内等比缩放进槽高（先按自然尺寸排版再整体
/// 缩小，绝不硬压高度挤裁文字）。整排宽于卡宽时
/// 同样等比缩小，不溢出、不折行撑高。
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
  /// 开关/星标/把手/主操作/移出/「更多」 都收进这一高，
  /// 不被大按钮撑高。随系统字号等比放大（见 build），
  /// 大字不裁文字。
  static const double railSlotMaxHeight = 32;

  /// 右侧控件之间的横间距（定版 8）：标题行调色板与
  /// 展开、开关层、底部操作同用这一值，固定不变。
  static const double controlSpacing = AppSpacing.sm;

  /// 标题行调色板与展开胶囊之间的横间距（同
  /// [controlSpacing]）。
  static const double railSpacing = controlSpacing;

  /// 控件层与上方内容（摘要/展开内容/标题行）之间的
  /// 竖间距（定版 10）；无控件时连间距一起不占位。
  static const double actionBarTopGap = AppSpacing.s10;

  /// 开关层与底部操作条每排最多几个等宽格；底部
  /// 固定三列右往左排、排满续下一排，溢出不进
  /// 「更多」 更多菜单，「更多」 钉最右下格。
  static const int maxPerRow = 3;

  /// 同一层内排与排之间的竖间距（定版 10）。
  static const double layerRowGap = AppSpacing.s10;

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
    this.attributeRow,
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

  /// 属性行：标题正下方的徽标/芯片行（处置/模式/
  /// 专属·共用/格式/标签等属性），整宽；没有属性
  /// 的卡传 null，不渲染、不占位。属性只在这里说
  /// 一次，摘要与展开内容不再重复同一属性。
  final Widget? attributeRow;

  /// 摘要字段，最多四个、去重，状态只说一次；
  /// 属性行下面整宽一行。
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
  /// 没有开关时进底部操作，按频率右往左排。
  final Widget? favoriteAction;

  /// 状态指示（选中勾/已指定等，不是开关）。
  /// 有开关层时排在主开关前面；没有开关时进
  /// 底部操作条。主开关请用 [mainSwitch]。
  final Widget? statusControl;

  /// 拖拽把手。有开关层时排在主开关前面；
  /// 没有开关时进底部操作条。
  final Widget? dragHandle;

  /// 主开关：摘要下方中间层主位（展开正下方），收藏/
  /// 拖拽/状态都在它前面。
  final Widget? mainSwitch;

  /// 其余开关：跟在主开关后面，中间层每排最多
  /// 三个、排满后其余右往左往下排。
  final List<Widget> switches;

  /// 底部主操作：每卡最常用那个，优先级仅次于
  /// 「更多」与移出，从最右下往左分配。多操作卡的
  /// 其余操作放 [extraActions]，不进「更多」。
  final Widget? primaryAction;

  /// 底部附加操作：按频率跟在主操作后面分配，
  /// 每排三个排满续上一排右往左，不进「更多」。
  final List<Widget> extraActions;

  /// 移出：优先级仅次于「更多」，紧贴「更多」左边
  /// （「更多」恒最右下格）。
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

  /// 展开内容，整宽在开关层下面、底部操作条上面；
  /// 折叠时隐藏（开关层/操作条仍在且不移位）。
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
    // handle / 「更多」 handed in by a page cannot stretch its row;
    // the cap grows with the text scale so large-text labels
    // are never clipped.
    final double textScale =
        MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6);
    final double slotCap = railSlotMaxHeight * textScale;
    final double titleMin = titleMinWidth * textScale;
    // Scale, never squeeze: the slot lays out at its
    // natural size (a 44-tall button keeps its internal
    // padding/text layout) and FittedBox shrinks the
    // whole painted slot into the cap. A plain
    // ConstrainedBox(maxHeight:) instead forced the
    // button itself to 32 and clipped its label
    // top/bottom on device.
    Widget capSlot(Widget slot) => ConstrainedBox(
          constraints: BoxConstraints(maxHeight: slotCap),
          child: FittedBox(fit: BoxFit.scaleDown, child: slot),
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
    // switch, below the expanded content, above the bottom
    // bar. It is a fixed three-column grid anchored right:
    // the main switch sits in the top-right cell （展开正
    // 下方）, 收藏/拖拽 immediately before it (left of it,
    // in that order), then 状态 and the remaining switches
    // continue right-to-left on the rows below, at most
    // three per row. Two items take the right two cells —
    // never split evenly across the width. Without a
    // switch, 收藏/状态/拖拽 join the bottom actions
    // instead of taking a layer of their own.
    final bool hasSwitchLayer = mainSwitch != null || switches.isNotEmpty;
    // Bottom actions in cell-allocation priority from the
    // bottom-right corner: 「更多」 first (bottom-right),
    // then 移出, then the primary action, then extras and
    // (on switch-less cards) 收藏/状态/拖拽. Overflow
    // continues right-to-left on the row above and never
    // collapses into 「更多」; a short top row leaves its
    // left cells blank instead of stretching, and two
    // actions take the right two cells, not an even split.
    final List<Widget> actions = <Widget>[
      if (moreAction != null) moreAction!,
      if (removeAction != null) removeAction!,
      if (primaryAction != null) primaryAction!,
      ...extraActions,
      if (!hasSwitchLayer && favoriteAction != null) favoriteAction!,
      if (!hasSwitchLayer && statusControl != null) statusControl!,
      if (!hasSwitchLayer && dragHandle != null) dragHandle!,
    ];
    // One control row: items hug the right edge with the
    // fixed [controlSpacing] between neighbours — no
    // equal-width cells, so 收藏/拖拽 sit immediately
    // before the main switch and two bottom actions sit
    // together at the right instead of splitting the
    // card width. Missing items leave no placeholder;
    // the rest shift right. A row wider than the card
    // scales down as a whole (spacing included) rather
    // than overflowing or wrapping mid-row.
    Widget controlRow(List<Widget?> row) {
      final List<Widget> items = <Widget>[
        for (final Widget? item in row)
          if (item != null) item,
      ];
      return SizedBox(
        width: double.infinity,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              for (int i = 0; i < items.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(width: controlSpacing),
                capSlot(items[i]),
              ],
            ],
          ),
        ),
      );
    }

    Widget grid(Key key, List<List<Widget?>> rows) => Column(
          key: key,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (int r = 0; r < rows.length; r++) ...<Widget>[
              if (r > 0) const SizedBox(height: layerRowGap),
              controlRow(rows[r]),
            ],
          ],
        );
    // Rows of [items] filled right-to-left starting at the
    // bottom row: items[0] is the bottom-right cell, the
    // next items walk left, then continue right-to-left
    // on the row above.
    List<List<Widget?>> bottomAnchoredRows(List<Widget> items) {
      final int rowCount = (items.length + maxPerRow - 1) ~/ maxPerRow;
      final List<List<Widget?>> rows = <List<Widget?>>[
        for (int r = 0; r < rowCount; r++)
          List<Widget?>.filled(maxPerRow, null),
      ];
      for (int i = 0; i < items.length; i++) {
        rows[rowCount - 1 - i ~/ maxPerRow][maxPerRow - 1 - i % maxPerRow] =
            items[i];
      }
      return rows;
    }

    Widget switchLayer() {
      // Anchor (main switch, else first switch) top-right;
      // 收藏/拖拽 immediately before it. Anything else
      // （状态 when 收藏+拖拽 already fill the row, and the
      // remaining switches) flows right-to-left below.
      final Widget anchor = mainSwitch ?? switches.first;
      final List<Widget> before = <Widget>[
        if (favoriteAction != null) favoriteAction!,
        if (dragHandle != null) dragHandle!,
      ];
      final List<Widget> overflow = <Widget>[
        if (statusControl != null && before.length >= maxPerRow - 1)
          statusControl!,
        ...(mainSwitch == null ? switches.skip(1) : switches),
      ];
      final List<Widget?> firstRow = List<Widget?>.filled(maxPerRow, null);
      firstRow[maxPerRow - 1] = anchor;
      final List<Widget> preceding = <Widget>[
        ...before,
        if (statusControl != null && before.length < maxPerRow - 1)
          statusControl!,
      ];
      for (int i = 0; i < preceding.length; i++) {
        firstRow[maxPerRow - 2 - i] = preceding[preceding.length - 1 - i];
      }
      final List<List<Widget?>> rows = <List<Widget?>>[firstRow];
      for (int start = 0; start < overflow.length; start += maxPerRow) {
        final List<Widget?> visual = List<Widget?>.filled(maxPerRow, null);
        for (int i = 0; i < maxPerRow && start + i < overflow.length; i++) {
          visual[maxPerRow - 1 - i] = overflow[start + i];
        }
        rows.add(visual);
      }
      return grid(const ValueKey<String>('sky-card-switch-layer'), rows);
    }

    Widget actionBar() => grid(
          const ValueKey<String>('sky-card-action-bar'),
          bottomAnchoredRows(actions),
        );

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
        if (attributeRow != null) ...<Widget>[
          const SizedBox(height: AppSpacing.s6),
          SizedBox(
            key: const ValueKey<String>('sky-card-attribute-row'),
            width: double.infinity,
            child: attributeRow,
          ),
        ],
        if (summaryContent != null) ...<Widget>[
          SizedBox(
              height: attributeRow == null ? AppSpacing.s6 : AppSpacing.xs),
          SizedBox(width: double.infinity, child: summaryContent),
        ],
        // 中间开关层 directly under the summary (main
        // switch in the right cell, under the expand
        // capsule): expanding the content below never
        // moves it. No switches, no layer.
        if (hasSwitchLayer) ...<Widget>[
          const SizedBox(height: actionBarTopGap),
          switchLayer(),
        ],
        if (child != null && isExpanded) ...<Widget>[
          const SizedBox(height: layerRowGap),
          SizedBox(width: double.infinity, child: child),
        ],
        // No actions, no bar and no gap: nothing placeholders.
        if (actions.isNotEmpty) ...<Widget>[
          const SizedBox(height: actionBarTopGap),
          actionBar(),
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
