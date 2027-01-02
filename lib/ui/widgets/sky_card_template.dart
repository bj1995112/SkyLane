import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import 'card_style.dart';

/// SkyLane 卡片标准模板（定版 2027-01-01，
/// 2027-01-01 晚规矩更新：属性行 + 右锚操作）。
///
/// 一种模板，左右两列：左列标题 + 属性行 + 摘要，
/// 右列调色板 + 展开/收起（展开胶囊保留文字）与
/// 其正下方的开关层。标题行只留标题 + 调色板 +
/// 展开/收起；标题下属性行（徽标/芯片等属性，
/// 没有属性的卡不渲染、不占位）；先排右侧开关，
/// 左侧属性/摘要避开右侧开关、保持定版间距，
/// 不占开关位置、不插入开关之间，摘要长短不把
/// 开关往下推；摘要在左列内整宽，最多四字段、
/// 去重、状态只说一次（[summaryWidget] 整块替换
/// 同守四字段上限，见其字段注释）；四字段按
/// 「事实」计数不按列表项/格子计数：一字段一事实，
/// 不许「·」拼多事实冒充一字段、格内明细逐个算，
/// 徽标/开关/星标已说的状态不重说，超出明细与
/// 全量值只进展开区（规则摘要只写计数+首项）；
/// 展开内容整宽在左右列下方，展开信息左对齐：
/// 段标题/标签/值靠左，值紧跟定宽标签左对齐换行，
/// 不标签贴左值贴右成墙；折叠时底部操作上提贴摘要/左列内容下方（间距 10）、不为右列高撑高留白，右列比左列高、底部行与右列竖直重叠时底部行在右列左侧靠右排（与右列间距 8）不与开关/星标重叠、也不沉到右列下方，展开时底部操作沉到展开内容下方卡片最底。中间开关层
/// （有主开关/其余开关时才渲染，紧跟展开正下方、
/// 展开内容上面，展开不移位）：
/// 靠右紧贴排（不做等宽三格），主开关在展开正下方
/// （最右），收藏/拖拽以固定间距紧贴它前面，其余
/// 开关右往左续排下一排，每排最多三个，只有两个
/// 也靠右紧贴不均分。没有主开关
/// 的卡收藏/拖拽/状态不沉底部，进右列紧跟展开
/// 正下方（上下间距 10，顺序收藏、拖拽、状态）。
/// 底部操作靠右紧贴排（不做等宽格），按优先级从
/// 最右下往左分配：「更多」最右下，其次移出、主操作，
/// 再附加操作，排满续上一排仍右往左；最常用操作
/// （编辑与测速/更新/连接同级）提到底部当主操作，
/// 不藏进「更多」，「更多」只放次要低频操作，
/// 只剩一项时该项提到底部并去掉「更多」；
/// 只有两个也靠右紧贴，不均分、不拉宽。
/// 一层什么都没有时不渲染、不占位。全站卡片都
/// 套这一模板。名称不截断（左列给标题留出右列
/// 与间距之外的全部宽度，长标题换行，不挤控件
/// 也不被控件挤没；含 [leading] 的标题区最小宽
/// [titleMinWidth] 保底，国旗 + 长名不竖排，
/// 窄卡按比例保底、右侧控件先收缩）。左列与
/// 右列的间距 [gap] 可拖动调节，高度自适应不裁切。
///
/// 定版间距（2027-01-01 晚补齐，不随卡片拉伸改变）：
/// 右侧控件之间左右 [controlSpacing]=8、上下
/// [layerRowGap]=10，边距用卡自带内边距不再叠加；
/// 左侧文字与右侧控件最小距离 [gap] 可调 8–32
/// 默认 14，文字不进控件之间、超出换行/下移；
/// 缺项不留空位、后面自动顶上，只剩一个靠最右；
/// 同层控件同高对齐，展开不改变右侧顺序与位置，
/// 折叠底部贴摘要、展开底部沉底。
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

  /// 摘要字段上限（定版四字段）：[summary] 与
  /// [summaryWidget] 同守。超四字段、字段重复、或
  /// 与开关/星标重复说同一状态时，调试期断言暴露
  /// 并打日志，release 不靠断言：模板先去重再截断
  /// 到四字段才渲染（见 build 的摘要防御），日志
  /// 只记丢弃个数、不记字段内容。
  static const int maxSummaryFields = 4;

  /// 摘要防御的纯逻辑入口（仅测试）：去重（同文案/
  /// 同 key/同一实例只留第一个）、去掉与开关/星标
  /// 重复的状态字段、截断到 [maxSummaryFields]。
  /// build 里同一逻辑在 release 真正生效，调试期
  /// 另有断言拦截，所以截断结果只能这样单测。
  @visibleForTesting
  static List<Widget> debugDefendSummaryFields(
    List<Widget> fields, {
    bool hasSwitch = false,
    bool hasFavorite = false,
  }) =>
      _defendSummaryFields(fields,
              hasSwitch: hasSwitch, hasFavorite: hasFavorite)
          .fields;

  /// [summaryWidget] 整块防御的纯逻辑入口（仅测试）：
  /// 直接排布的字段（Wrap/Row/Column 的非间距子件，
  /// 单子包装穿透）同守去重 + 四字段截断；单个自绘
  /// 控件按一块计、原样返回，其内部字段上限由该
  /// 控件自己的断言守，模板从外面拆不开。
  @visibleForTesting
  static Widget debugDefendSummaryWidget(
    Widget widget, {
    bool hasSwitch = false,
    bool hasFavorite = false,
  }) =>
      _defendSummaryWidget(widget,
              hasSwitch: hasSwitch, hasFavorite: hasFavorite)
          .widget;

  /// 左列标题区（含 [leading] 国旗/图标块）留的
  /// 最小宽（随系统字号放大、封顶卡宽 60%，见
  /// build 与 _RenderCardUpperColumns）：右列
  /// 调色板+展开胶囊与开关行的自然宽会吃光整行，
  /// 只留几十宽时国旗 + 长名被挤成一字一行的
  /// 竖排；这时右侧控件先收缩（展开胶囊文字省略、
  /// 开关行等比缩小），标题区至少留这一宽换行，
  /// 不截断也不竖排。卡宽不足约 200 时按 60%
  /// 比例保底，控件继续收缩、不溢出。
  static const double titleMinWidth = 120;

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
  /// 专属·共用/格式/标签等属性），左列内整宽、
  /// 避开右列开关；没有属性的卡传 null，不渲染、
  /// 不占位。属性只在这里说一次，摘要与展开
  /// 内容不再重复同一属性。
  final Widget? attributeRow;

  /// 摘要字段，最多四个、去重，状态只说一次；
  /// 属性行下面左列内整宽排，避开右列开关。
  final List<Widget> summary;

  /// 标题前的身份件（图标块 / 地区块等），在标题行内，
  /// 不进操作条、不改变操作顺序。
  final Widget? leading;

  /// 标题行整行替换（名称+徽标行等真实字段）；为空时用
  /// [title] 文字渲染，名称不截断的规矩由调用方守住。
  final Widget? titleWidget;

  /// 摘要区整块替换（真实字段行）；为空时用 [summary]
  /// 的 Wrap 渲染。给了它就不再渲染 [summary]，状态仍
  /// 只说一次、字段仍最多四个：模板在 build 里防御
  /// 它直接排布的字段（Wrap/Row/Column 等多子容器
  /// 的非间距子件，单子包装如 Opacity/Padding 会
  /// 穿透），超四/重复调试期断言+日志暴露、release
  /// 去重截断后渲染；单个自绘控件（如四格小格）
  /// 按一块计、原样渲染，其内部字段上限由该控件
  /// 自己的断言守（如 HomeCardSummaryTiles）。
  final Widget? summaryWidget;

  /// 标题行：调色板（单独设画布）。
  final Widget? palette;

  /// 标题行：展开状态；null 表示不可展开，不占位。
  final bool? expanded;
  final ValueChanged<bool>? onExpansionChanged;

  /// 收藏（星标）。有开关层时排在主开关前面；
  /// 没有主开关时进右列紧跟展开正下方。
  final Widget? favoriteAction;

  /// 状态指示（选中勾/已指定等，不是开关）。
  /// 有开关层时排在主开关前面；没有主开关时进
  /// 右列紧跟展开正下方。主开关请用 [mainSwitch]。
  final Widget? statusControl;

  /// 拖拽把手。有开关层时排在主开关前面；
  /// 没有主开关时进右列紧跟展开正下方。
  final Widget? dragHandle;

  /// 主开关：中间层主位（展开正下方，先排右侧开关），收藏/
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

  /// 左列（标题/属性/摘要）与右列（调色板/展开/开关）
  /// 之间的最小间距，调色板面板滑杆调节，8–32、
  /// 默认 14（见 [CardCustomStyle.railGap]）。
  final double gap;

  /// 展开胶囊的键（测试定位/存量键复用）；为空用通用键。
  final Key? foldKey;

  /// 展开内容已含摘要字段时展开隐藏摘要，状态只说一次；
  /// 条目卡摘要与信息段已去重，保持常显（默认）。
  final bool hideSummaryWhenExpanded;

  /// 展开内容，整宽在左右列下面、底部操作条上面；
  /// 折叠时隐藏（右列开关/操作条顺序不变，开关
  /// 不随展开移位；折叠底部贴摘要，展开底部沉底）。
  final Widget? child;

  double get _gap => gap.isFinite
      ? gap.clamp(CardCustomStyle.minRailGap, CardCustomStyle.maxRailGap)
      : CardCustomStyle.defaultRailGap;

  @override
  Widget build(BuildContext context) {
    final bool isExpanded = expanded ?? true;
    final bool hasSwitch = mainSwitch != null || switches.isNotEmpty;
    // 摘要防御（定版四字段、去重、状态只说一次）：
    // 先算出去重/截断后的字段，调试期断言+日志
    // 暴露调用方超限，release 断言被剥掉、直接用
    // 防御后的字段渲染，不把超四/重复摘要带上屏。
    // 日志只记丢弃个数，不记字段内容（节点名等）。
    void reportSummaryDefense(int dropped, String what) {
      if (dropped == 0) return;
      debugPrint('SkyCardTemplate 摘要防御：$what 丢弃 $dropped 个'
          '超四/重复字段，release 已去重截断到 '
          '$maxSummaryFields 字段，请修正调用方');
      assert(
        dropped == 0,
        '摘要最多四字段且不重复、状态只说一次（$what 丢弃 $dropped 个）',
      );
    }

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
    Widget? summaryContent;
    if (showSummary && summaryWidget != null) {
      final ({Widget widget, int dropped}) defended = _defendSummaryWidget(
        summaryWidget!,
        hasSwitch: hasSwitch,
        hasFavorite: favoriteAction != null,
      );
      reportSummaryDefense(defended.dropped, 'summaryWidget');
      summaryContent = defended.widget;
    } else if (showSummary) {
      final ({List<Widget> fields, int dropped}) defended =
          _defendSummaryFields(
        summary,
        hasSwitch: hasSwitch,
        hasFavorite: favoriteAction != null,
      );
      reportSummaryDefense(defended.dropped, 'summary');
      summaryContent = defended.fields.isEmpty
          ? null
          : DefaultTextStyle(
              style: AppText.of(context).bodySmall(),
              child: IconTheme(
                data: IconThemeData(color: context.palette.textMuted, size: 18),
                child: Wrap(
                  spacing: AppSpacing.s7,
                  runSpacing: AppSpacing.xs,
                  children: defended.fields,
                ),
              ),
            );
    }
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
    // 右列层（展开正下方）：先排右侧开关，左列
    // 属性/摘要避开它、保持定版间距，不占它的位置、
    // 不插入开关之间。有主开关时主开关在展开正
    // 下方最右，收藏/拖拽紧贴它前面，其余开关
    // 右往左续排下一排、每排最多三个，只有两个
    // 也靠右紧贴不均分。没有主开关时收藏/拖拽/
    // 状态不沉底部，进右列紧跟展开正下方一排
    // （顺序收藏、拖拽、状态，靠右紧贴、间距 8，
    // 与展开上下间距 10），其余开关在其下右往左
    // 排；连收藏/拖拽/状态也没有时，其余开关从
    // 展开正下方按传入顺序（频率）右往左排。
    final bool hasRightLayer = mainSwitch != null ||
        switches.isNotEmpty ||
        favoriteAction != null ||
        dragHandle != null ||
        statusControl != null;
    // Bottom actions in cell-allocation priority from the
    // bottom-right corner: 「更多」 first (bottom-right),
    // then 移出, then the primary action, then extras. Overflow
    // continues right-to-left on the row above and never
    // collapses into 「更多」; a short top row leaves its
    // left cells blank instead of stretching, and two
    // actions take the right two cells, not an even split.
    // 收藏/拖拽/状态永远不进底部（见右列层）。
    final List<Widget> actions = <Widget>[
      if (moreAction != null) moreAction!,
      if (removeAction != null) removeAction!,
      if (primaryAction != null) primaryAction!,
      ...extraActions,
    ];
    // One control row: items hug the right edge with the
    // fixed [controlSpacing] between neighbours — no
    // equal-width cells, so 收藏/拖拽 sit immediately
    // before the main switch and two bottom actions sit
    // together at the right instead of splitting the
    // card width. Missing items leave no placeholder;
    // the rest shift right. The row shrink-wraps to its
    // natural width (the right column is only as wide
    // as its widest row, so the left column keeps the
    // rest); a row wider than the space it is given
    // (right-column cap / card width) scales down as a
    // whole (spacing included) rather than overflowing
    // or wrapping mid-row.
    Widget controlRow(List<Widget?> row) {
      final List<Widget> items = <Widget>[
        for (final Widget? item in row)
          if (item != null) item,
      ];
      return FittedBox(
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
      );
    }

    Widget grid(Key key, List<List<Widget?>> rows) => Column(
          key: key,
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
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

    // 其余开关右往左排、每排最多三个：第一个开关在
    // 该排最右，后面的往左续，排满往下再右往左。
    List<List<Widget?>> switchRows(List<Widget> items) {
      final List<List<Widget?>> rows = <List<Widget?>>[];
      for (int start = 0; start < items.length; start += maxPerRow) {
        final List<Widget?> visual = List<Widget?>.filled(maxPerRow, null);
        for (int i = 0; i < maxPerRow && start + i < items.length; i++) {
          visual[maxPerRow - 1 - i] = items[start + i];
        }
        rows.add(visual);
      }
      return rows;
    }

    Widget rightLayer() {
      if (mainSwitch == null) {
        // 无主开关：收藏/拖拽/状态一排紧跟展开正
        // 下方（左→右顺序收藏、拖拽、状态，整排
        // 靠右），其余开关在其下右往左排；没有
        // 收藏/拖拽/状态时开关直接顶到展开下方。
        final List<Widget> head = <Widget>[
          if (favoriteAction != null) favoriteAction!,
          if (dragHandle != null) dragHandle!,
          if (statusControl != null) statusControl!,
        ];
        return grid(
          const ValueKey<String>('sky-card-switch-layer'),
          <List<Widget?>>[
            if (head.isNotEmpty) head,
            ...switchRows(switches),
          ],
        );
      }
      // 有主开关：主开关展开正下方最右，收藏/拖拽
      // 紧贴它前面；状态在第一排还有位时排在它们
      // 与主开关之间（收藏+拖拽已占满时续下一排
      // 最右），其余开关右往左往下排。
      final List<Widget> before = <Widget>[
        if (favoriteAction != null) favoriteAction!,
        if (dragHandle != null) dragHandle!,
      ];
      final List<Widget> overflow = <Widget>[
        if (statusControl != null && before.length >= maxPerRow - 1)
          statusControl!,
        ...switches,
      ];
      final List<Widget?> firstRow = List<Widget?>.filled(maxPerRow, null);
      firstRow[maxPerRow - 1] = mainSwitch;
      final List<Widget> preceding = <Widget>[
        ...before,
        if (statusControl != null && before.length < maxPerRow - 1)
          statusControl!,
      ];
      for (int i = 0; i < preceding.length; i++) {
        firstRow[maxPerRow - 2 - i] = preceding[preceding.length - 1 - i];
      }
      return grid(
        const ValueKey<String>('sky-card-switch-layer'),
        <List<Widget?>>[firstRow, ...switchRows(overflow)],
      );
    }

    // Bottom bar spans the width it is given (card
    // width, or the width left of the right layer when
    // the folded bar row would overlap it) and its
    // rows hug that width's right edge; the right
    // layer shrink-wraps inside the right column.
    Widget actionBar() => SizedBox(
          width: double.infinity,
          child: grid(
            const ValueKey<String>('sky-card-action-bar'),
            bottomAnchoredRows(actions),
          ),
        );

    // Left column under the title: attribute row, then
    // summary, each filling the left column's width and
    // avoiding the right column at [_gap]. Absent rows
    // render nothing and take no space (no placeholder
    // pushing the switches or the summary down).
    final Widget? leftRest = attributeRow == null && summaryContent == null
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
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
                    height:
                        attributeRow == null ? AppSpacing.s6 : AppSpacing.xs),
                SizedBox(width: double.infinity, child: summaryContent),
              ],
            ],
          );

    // 左右列 + 展开内容 + 底部操作同一个 render
    // object 排：右列先排（调色板+展开与标题第一
    // 行对齐，右列层紧跟展开正下方），左列标题/
    // 属性/摘要避开右列，摘要再长也不把开关往下
    // 推、展开不移右列。展开内容整宽在左右列下方，
    // 展开时底部沉到其下卡片最底；折叠（或展开
    // 但无展开内容）时底部上提贴左列内容下方
    // 间距 10，不为右列高撑高留白。底部条始终
    // 同一个子槽，展开/折叠切换不重挂载丢状态。
    // 没有右列层就不渲染；没有调色板/展开时右列
    // 层顶到右列顶部（缺项顶上）；没有底部操作
    // 就没有底部条、也不占间距。
    return _CardUpperColumns(
      gap: _gap,
      titleMinWidth: titleMin,
      title: titleWithLeading,
      leftRest: leftRest,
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
      switchLayer: hasRightLayer ? rightLayer() : null,
      expandedChild: child != null && isExpanded
          ? SizedBox(width: double.infinity, child: child)
          : null,
      bottomBar: actions.isEmpty ? null : actionBar(),
    );
  }
}

/// 摘要防御：字段去重 + 状态只说一次 + 截断到
/// [SkyCardTemplate.maxSummaryFields]。返回保留的
/// 字段与丢弃个数；build 据此调试期断言+日志、
/// release 直接渲染防御后的字段。去重口径：同一
/// 实例、同 key、或提取文案相同（去空白后）只留
/// 第一个；有开关时「已启用」类字段、有星标时
/// 「已收藏」字段与控件重复说同一状态，丢弃。
/// 提取不到文案又没 key 的字段不猜、不去重。
({List<Widget> fields, int dropped}) _defendSummaryFields(
  List<Widget> fields, {
  required bool hasSwitch,
  required bool hasFavorite,
}) {
  final List<Widget> kept = <Widget>[];
  final Set<String> seen = <String>{};
  int dropped = 0;
  for (final Widget field in fields) {
    final String? text = _summaryFieldText(field);
    final String normalized = (text ?? '').replaceAll(RegExp(r'\s+'), '');
    final bool repeatsSwitchState = hasSwitch &&
        normalized.length <= 10 &&
        (normalized.contains('已启用') ||
            normalized.contains('已开启') ||
            normalized.contains('启用中'));
    final bool repeatsFavoriteState =
        hasFavorite && normalized.length <= 10 && normalized.contains('已收藏');
    if (repeatsSwitchState || repeatsFavoriteState) {
      dropped++;
      continue;
    }
    final String? identity = normalized.isNotEmpty
        ? 'text:$normalized'
        : field.key == null
            ? null
            : 'key:${field.key}';
    final bool duplicate = kept.any((Widget k) => identical(k, field)) ||
        (identity != null && !seen.add(identity));
    if (duplicate) {
      dropped++;
      continue;
    }
    kept.add(field);
  }
  if (kept.length > SkyCardTemplate.maxSummaryFields) {
    dropped += kept.length - SkyCardTemplate.maxSummaryFields;
    kept.removeRange(SkyCardTemplate.maxSummaryFields, kept.length);
  }
  return (fields: kept, dropped: dropped);
}

/// [SkyCardTemplate.summaryWidget] 整块防御：单子
/// 包装（规则卡的 Opacity 等）穿透后，Wrap/Row/
/// Column 直接排布的非间距子件是字段（连接卡
/// Column 里的 SizedBox 间距不算字段），同守
/// [_defendSummaryFields] 的去重 + 四字段截断，
/// 容器按原排布属性重建、间距件只保留在保留
/// 字段之间。单个自绘控件（单行 Text、四格小格
/// 等）按一块计、原样返回：其内部字段上限由该
/// 控件自己的断言守（如 HomeCardSummaryTiles 的
/// items 上限），模板从外面拆不开、也不猜拆。
({Widget widget, int dropped}) _defendSummaryWidget(
  Widget widget, {
  required bool hasSwitch,
  required bool hasFavorite,
}) {
  final List<Widget>? children = switch (widget) {
    Flex(:final children) => children,
    Wrap(:final children) => children,
    _ => null,
  };
  if (children != null) {
    final List<Widget> fields = <Widget>[
      for (final Widget child in children)
        if (!_isSummarySpacer(child)) child,
    ];
    final ({List<Widget> fields, int dropped}) defended = _defendSummaryFields(
        fields,
        hasSwitch: hasSwitch,
        hasFavorite: hasFavorite);
    if (defended.dropped == 0) return (widget: widget, dropped: 0);
    // 按原顺序重组：保留字段照留，间距件只留保留
    // 字段之间的（首尾间距不留空位）。同一实例
    // 出现多次时按保留个数逐个消费，不全留。
    final List<Widget> keptPool = List<Widget>.of(defended.fields);
    final List<Widget> rebuilt = <Widget>[];
    for (final Widget child in children) {
      if (_isSummarySpacer(child)) {
        if (rebuilt.isNotEmpty && keptPool.isNotEmpty) rebuilt.add(child);
        continue;
      }
      final int index = keptPool.indexWhere((Widget k) => identical(k, child));
      if (index >= 0) {
        keptPool.removeAt(index);
        rebuilt.add(child);
      }
    }
    while (rebuilt.isNotEmpty && _isSummarySpacer(rebuilt.last)) {
      rebuilt.removeLast();
    }
    final Widget container = switch (widget) {
      Wrap(
        :final key,
        :final direction,
        :final alignment,
        :final spacing,
        :final runAlignment,
        :final runSpacing,
        :final crossAxisAlignment,
        :final textDirection,
        :final verticalDirection,
        :final clipBehavior
      ) =>
        Wrap(
          key: key,
          direction: direction,
          alignment: alignment,
          spacing: spacing,
          runAlignment: runAlignment,
          runSpacing: runSpacing,
          crossAxisAlignment: crossAxisAlignment,
          textDirection: textDirection,
          verticalDirection: verticalDirection,
          clipBehavior: clipBehavior,
          children: rebuilt,
        ),
      Flex(
        :final key,
        :final direction,
        :final mainAxisAlignment,
        :final mainAxisSize,
        :final crossAxisAlignment,
        :final textDirection,
        :final verticalDirection,
        :final textBaseline,
        :final clipBehavior,
        :final spacing
      ) =>
        Flex(
          key: key,
          direction: direction,
          mainAxisAlignment: mainAxisAlignment,
          mainAxisSize: mainAxisSize,
          crossAxisAlignment: crossAxisAlignment,
          textDirection: textDirection,
          verticalDirection: verticalDirection,
          textBaseline: textBaseline,
          clipBehavior: clipBehavior,
          spacing: spacing,
          children: rebuilt,
        ),
      _ => widget,
    };
    return (widget: container, dropped: defended.dropped);
  }
  final Widget? child = _singleChildOf(widget);
  if (child == null) return (widget: widget, dropped: 0);
  final ({Widget widget, int dropped}) defended = _defendSummaryWidget(
    child,
    hasSwitch: hasSwitch,
    hasFavorite: hasFavorite,
  );
  if (defended.dropped == 0) return (widget: widget, dropped: 0);
  return (
    widget: _rebuildSummaryWrapper(widget, defended.widget),
    dropped: defended.dropped,
  );
}

bool _isSummarySpacer(Widget widget) =>
    widget is SizedBox || widget is Spacer || widget is Divider;

/// 单子包装的子件（穿透计数/防御用）；多子容器与
/// 自绘控件返回 null。
Widget? _singleChildOf(Widget widget) => switch (widget) {
      AbsorbPointer(:final child) => child,
      Align(:final child) => child,
      ClipOval(:final child) => child,
      ClipPath(:final child) => child,
      ClipRRect(:final child) => child,
      ClipRect(:final child) => child,
      ColoredBox(:final child) => child,
      ConstrainedBox(:final child) => child,
      DecoratedBox(:final child) => child,
      DefaultTextStyle(:final child) => child,
      FittedBox(:final child) => child,
      Flexible(:final child) => child,
      GestureDetector(:final child) => child,
      IconTheme(:final child) => child,
      IgnorePointer(:final child) => child,
      InkWell(:final child) => child,
      KeyedSubtree(:final child) => child,
      Material(:final child) => child,
      Opacity(:final child) => child,
      Padding(:final child) => child,
      Semantics(:final child) => child,
      SizedBox(:final child) => child,
      Transform(:final child) => child,
      Visibility(:final child) => child,
      _ => null,
    };

/// 防御重建时把单子包装套回去（常用包装保属性；
/// 属性太多的 Material/GestureDetector 等在防御
/// 路径下只保留子件——这条路只在 release 超限/
/// 重复时走，正常卡片原样渲染不进这里）。
Widget _rebuildSummaryWrapper(Widget wrapper, Widget child) =>
    switch (wrapper) {
      Opacity(:final key, :final opacity, :final alwaysIncludeSemantics) =>
        Opacity(
          key: key,
          opacity: opacity,
          alwaysIncludeSemantics: alwaysIncludeSemantics,
          child: child,
        ),
      Padding(:final key, :final padding) =>
        Padding(key: key, padding: padding, child: child),
      Align(
        :final key,
        :final alignment,
        :final widthFactor,
        :final heightFactor
      ) =>
        Align(
          key: key,
          alignment: alignment,
          widthFactor: widthFactor,
          heightFactor: heightFactor,
          child: child,
        ),
      SizedBox(:final key, :final width, :final height) =>
        SizedBox(key: key, width: width, height: height, child: child),
      ConstrainedBox(:final key, :final constraints) =>
        ConstrainedBox(key: key, constraints: constraints, child: child),
      DecoratedBox(:final key, :final decoration, :final position) =>
        DecoratedBox(
            key: key, decoration: decoration, position: position, child: child),
      ColoredBox(:final key, :final color) =>
        ColoredBox(key: key, color: color, child: child),
      DefaultTextStyle(
        :final key,
        :final style,
        :final textAlign,
        :final softWrap,
        :final overflow,
        :final maxLines,
        :final textWidthBasis,
        :final textHeightBehavior
      ) =>
        DefaultTextStyle(
          key: key,
          style: style,
          textAlign: textAlign,
          softWrap: softWrap,
          overflow: overflow,
          maxLines: maxLines,
          textWidthBasis: textWidthBasis,
          textHeightBehavior: textHeightBehavior,
          child: child,
        ),
      IconTheme(:final key, :final data) =>
        IconTheme(key: key, data: data, child: child),
      KeyedSubtree(:final key) => KeyedSubtree(key: key!, child: child),
      IgnorePointer(:final key, :final ignoring) =>
        IgnorePointer(key: key, ignoring: ignoring, child: child),
      AbsorbPointer(:final key, :final absorbing) =>
        AbsorbPointer(key: key, absorbing: absorbing, child: child),
      ClipRRect(:final key, :final borderRadius, :final clipBehavior) =>
        ClipRRect(
          key: key,
          borderRadius: borderRadius,
          clipBehavior: clipBehavior,
          child: child,
        ),
      ClipRect(:final key, :final clipBehavior) =>
        ClipRect(key: key, clipBehavior: clipBehavior, child: child),
      ClipOval(:final key, :final clipBehavior) =>
        ClipOval(key: key, clipBehavior: clipBehavior, child: child),
      ClipPath(:final key, :final clipper, :final clipBehavior) => ClipPath(
          key: key, clipper: clipper, clipBehavior: clipBehavior, child: child),
      FittedBox(
        :final key,
        :final fit,
        :final alignment,
        :final clipBehavior
      ) =>
        FittedBox(
          key: key,
          fit: fit,
          alignment: alignment,
          clipBehavior: clipBehavior,
          child: child,
        ),
      Flexible(:final key, :final flex, :final fit) =>
        Flexible(key: key, flex: flex, fit: fit, child: child),
      Transform(
        :final key,
        :final transform,
        :final origin,
        :final alignment,
        :final transformHitTests,
        :final filterQuality
      ) =>
        Transform(
          key: key,
          transform: transform,
          origin: origin,
          alignment: alignment,
          transformHitTests: transformHitTests,
          filterQuality: filterQuality,
          child: child,
        ),
      _ => child,
    };

/// 字段的文案（去重身份用）：穿透单子包装取
/// Text/RichText 纯文案，多子容器拼直接子件文案；
/// 提取不到返回 null（不猜、不去重）。
String? _summaryFieldText(Widget widget) {
  final Widget? child = _singleChildOf(widget);
  if (child != null) return _summaryFieldText(child);
  return switch (widget) {
    Text(:final data, :final textSpan) => data ?? textSpan?.toPlainText(),
    RichText(:final text) => text.toPlainText(),
    Flex(:final children) ||
    Wrap(:final children) =>
      children.map(_summaryFieldText).whereType<String>().join('|'),
    _ => null,
  };
}

/// 左右列上部：左列标题 + 属性/摘要，右列调色板+展开
/// 与其正下方的开关层。右列先排（宽度取调色板+展开行
/// 与开关层最宽一排，封顶为卡宽减间距减标题最小宽，
/// 窄时展开胶囊省略、开关行等比收缩），左列拿到其余
/// 宽度（至少标题最小宽、含 leading，国旗 + 长名
/// 不竖排），属性/摘要在左列内整宽避开开关、与右列
/// 保持 [gap]，不占开关位置、不插入开关之间。
/// 调色板/展开与标题第一行对齐（标题多行时控件
/// 顶边与标题顶边齐平，不随标题行数往下沉；标题
/// 单行比控件矮时标题在控件高内居中），属性/摘要
/// 在标题区（两者较高者）下方；右列层顶边钉在
/// 调色板/展开行底边 + [SkyCardTemplate.layerRowGap]，
/// 与左列摘要长短无关；没有调色板/展开时右列层
/// 顶到右列顶部（缺项顶上）。展开内容整宽在左右
/// 列下方、底部沉到其下最底；折叠底部贴左列内容
/// 下方间距 10，卡高取底部底边与右列底边较高者，
/// 不为右列高把底部撑到右列下方留大空白，底部行
/// 与右列竖直重叠时在右列左侧靠右排不重叠。
class _CardUpperColumns extends MultiChildRenderObjectWidget {
  _CardUpperColumns({
    required this.gap,
    required this.titleMinWidth,
    required Widget title,
    required Widget? leftRest,
    required Widget? controls,
    required Widget? switchLayer,
    required Widget? expandedChild,
    required Widget? bottomBar,
  })  : hasLeftRest = leftRest != null,
        hasControls = controls != null,
        hasSwitchLayer = switchLayer != null,
        hasExpandedChild = expandedChild != null,
        hasBottomBar = bottomBar != null,
        super(children: <Widget>[
          title,
          leftRest ?? const SizedBox.shrink(),
          controls ?? const SizedBox.shrink(),
          switchLayer ?? const SizedBox.shrink(),
          expandedChild ?? const SizedBox.shrink(),
          bottomBar ?? const SizedBox.shrink(),
        ]);

  final double gap;
  final double titleMinWidth;
  final bool hasLeftRest;
  final bool hasControls;
  final bool hasSwitchLayer;
  final bool hasExpandedChild;
  final bool hasBottomBar;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCardUpperColumns(
        gap: gap,
        titleMinWidth: titleMinWidth,
        hasLeftRest: hasLeftRest,
        hasControls: hasControls,
        hasSwitchLayer: hasSwitchLayer,
        hasExpandedChild: hasExpandedChild,
        hasBottomBar: hasBottomBar,
      );

  @override
  void updateRenderObject(
      BuildContext context, _RenderCardUpperColumns renderObject) {
    renderObject.gap = gap;
    renderObject.titleMinWidth = titleMinWidth;
    renderObject.hasLeftRest = hasLeftRest;
    renderObject.hasControls = hasControls;
    renderObject.hasSwitchLayer = hasSwitchLayer;
    renderObject.hasExpandedChild = hasExpandedChild;
    renderObject.hasBottomBar = hasBottomBar;
  }
}

class _ColumnsParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderCardUpperColumns extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ColumnsParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _ColumnsParentData> {
  _RenderCardUpperColumns({
    required double gap,
    required double titleMinWidth,
    required bool hasLeftRest,
    required bool hasControls,
    required bool hasSwitchLayer,
    required bool hasExpandedChild,
    required bool hasBottomBar,
  })  : _gap = gap,
        _titleMinWidth = titleMinWidth,
        _hasLeftRest = hasLeftRest,
        _hasControls = hasControls,
        _hasSwitchLayer = hasSwitchLayer,
        _hasExpandedChild = hasExpandedChild,
        _hasBottomBar = hasBottomBar;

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

  bool _hasLeftRest;
  bool get hasLeftRest => _hasLeftRest;
  set hasLeftRest(bool value) {
    if (_hasLeftRest == value) return;
    _hasLeftRest = value;
    markNeedsLayout();
  }

  bool _hasControls;
  bool get hasControls => _hasControls;
  set hasControls(bool value) {
    if (_hasControls == value) return;
    _hasControls = value;
    markNeedsLayout();
  }

  bool _hasSwitchLayer;
  bool get hasSwitchLayer => _hasSwitchLayer;
  set hasSwitchLayer(bool value) {
    if (_hasSwitchLayer == value) return;
    _hasSwitchLayer = value;
    markNeedsLayout();
  }

  bool _hasExpandedChild;
  bool get hasExpandedChild => _hasExpandedChild;
  set hasExpandedChild(bool value) {
    if (_hasExpandedChild == value) return;
    _hasExpandedChild = value;
    markNeedsLayout();
  }

  bool _hasBottomBar;
  bool get hasBottomBar => _hasBottomBar;
  set hasBottomBar(bool value) {
    if (_hasBottomBar == value) return;
    _hasBottomBar = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ColumnsParentData) {
      child.parentData = _ColumnsParentData();
    }
  }

  RenderBox get _title => firstChild!;
  RenderBox get _leftRest => childAfter(_title)!;
  RenderBox get _controls => childAfter(_leftRest)!;
  RenderBox get _switchLayer => childAfter(_controls)!;
  RenderBox get _expandedChild => childAfter(_switchLayer)!;
  RenderBox get _bottomBar => childAfter(_expandedChild)!;

  bool get _hasRight => _hasControls || _hasSwitchLayer;

  /// Widest the right column may be: everything except
  /// the gap and the title area's reserved minimum
  /// (itself capped at 60% of the card so a very narrow
  /// card still leaves the controls a usable share and
  /// they shrink instead of overflowing). Unbounded
  /// widths keep the right column at natural width.
  double _rightMaxWidth(double maxWidth) {
    if (!maxWidth.isFinite) return maxWidth;
    final double reserve =
        _titleMinWidth < maxWidth * 0.6 ? _titleMinWidth : maxWidth * 0.6;
    final double cap = maxWidth - _gap - reserve;
    return cap > 0 ? cap : 0;
  }

  /// One layout pass shared by dry and real layout:
  /// right column first, then the left column in the
  /// width that remains, then the expanded content /
  /// bottom bar under them.
  ({
    Size size,
    Offset title,
    Offset leftRest,
    Offset controls,
    Offset switchLayer,
    Offset expandedChild,
    Offset bottomBar,
  }) _layout(
    BoxConstraints constraints,
    Size Function(RenderBox child, BoxConstraints constraints) layoutChild,
  ) {
    final double maxWidth = constraints.maxWidth;
    final double rightCap = _hasRight ? _rightMaxWidth(maxWidth) : 0;
    final Size controlsSize =
        layoutChild(_controls, BoxConstraints(maxWidth: rightCap));
    final Size switchSize =
        layoutChild(_switchLayer, BoxConstraints(maxWidth: rightCap));
    final double rightWidth = controlsSize.width > switchSize.width
        ? controlsSize.width
        : switchSize.width;
    final double leftWidth = !maxWidth.isFinite
        ? maxWidth
        : _hasRight
            ? (maxWidth - _gap - rightWidth > 0
                ? maxWidth - _gap - rightWidth
                : 0)
            : maxWidth;
    final Size titleSize =
        layoutChild(_title, BoxConstraints(maxWidth: leftWidth));
    final Size leftRestSize =
        layoutChild(_leftRest, BoxConstraints(maxWidth: leftWidth));
    final double titleAreaHeight = titleSize.height > controlsSize.height
        ? titleSize.height
        : controlsSize.height;
    final double leftContentWidth = titleSize.width > leftRestSize.width
        ? titleSize.width
        : leftRestSize.width;
    final double width = maxWidth.isFinite
        ? maxWidth
        : leftContentWidth + (_hasRight ? _gap + rightWidth : 0);
    // 调色板/展开对齐标题第一行：控件顶边钉在卡顶，
    // 标题多行时不把控件往下带；标题单行比控件矮
    // 时标题在控件高内居中（与单行时观感一致）。
    final Offset controlsOffset = Offset(width - controlsSize.width, 0);
    final Offset titleOffset = Offset(
      0,
      titleSize.height < controlsSize.height
          ? (controlsSize.height - titleSize.height) / 2
          : 0,
    );
    final Offset switchOffset = Offset(
      width - switchSize.width,
      _hasControls ? controlsSize.height + SkyCardTemplate.layerRowGap : 0,
    );
    final double leftBottom = titleAreaHeight + leftRestSize.height;
    final double switchBottom = switchOffset.dy + switchSize.height;
    final double upperBottom =
        leftBottom > switchBottom ? leftBottom : switchBottom;

    Offset expandedOffset = Offset.zero;
    Offset bottomOffset = Offset.zero;
    double height;
    if (_hasExpandedChild) {
      // 展开：内容整宽在左右列下方，底部沉到展开
      // 内容下方卡片最底（间距 10），右列不移位。
      final Size expandedSize =
          layoutChild(_expandedChild, BoxConstraints(maxWidth: width));
      final double expandedTop = upperBottom + SkyCardTemplate.layerRowGap;
      expandedOffset = Offset(0, expandedTop);
      final double expandedBottom = expandedTop + expandedSize.height;
      if (_hasBottomBar) {
        final Size bottomSize =
            layoutChild(_bottomBar, BoxConstraints(maxWidth: width));
        final double bottomTop =
            expandedBottom + SkyCardTemplate.actionBarTopGap;
        bottomOffset = Offset(0, bottomTop);
        height = bottomTop + bottomSize.height;
      } else {
        layoutChild(_bottomBar, const BoxConstraints());
        height = expandedBottom;
      }
    } else {
      layoutChild(_expandedChild, const BoxConstraints());
      if (_hasBottomBar) {
        // 折叠：底部上提贴左列内容下方间距 10，不
        // 沉到右列下方撑高留白；卡高取底部底边与
        // 右列底边较高者。底部行与右列层竖直重叠
        // 时（右列比左列高），底部行改在右列层左
        // 侧靠右排、与右列层间距 8，不与开关/星标
        // 重叠；不重叠时整宽靠右、「更多」最右下。
        final double bottomTop = leftBottom + SkyCardTemplate.actionBarTopGap;
        final bool overlapsRightLayer =
            _hasSwitchLayer && switchBottom > bottomTop;
        final double bottomWidth = overlapsRightLayer
            ? (width - switchSize.width - SkyCardTemplate.controlSpacing > 0
                ? width - switchSize.width - SkyCardTemplate.controlSpacing
                : 0)
            : width;
        final Size bottomSize =
            layoutChild(_bottomBar, BoxConstraints(maxWidth: bottomWidth));
        bottomOffset = Offset(0, bottomTop);
        final double bottomBottom = bottomTop + bottomSize.height;
        height = bottomBottom > upperBottom ? bottomBottom : upperBottom;
      } else {
        layoutChild(_bottomBar, const BoxConstraints());
        height = upperBottom;
      }
    }
    return (
      size: constraints.constrain(Size(width, height)),
      title: titleOffset,
      leftRest: Offset(0, titleAreaHeight),
      controls: controlsOffset,
      switchLayer: switchOffset,
      expandedChild: expandedOffset,
      bottomBar: bottomOffset,
    );
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => _layout(constraints,
      (RenderBox child, BoxConstraints c) => child.getDryLayout(c)).size;

  @override
  void performLayout() {
    final ({
      Size size,
      Offset title,
      Offset leftRest,
      Offset controls,
      Offset switchLayer,
      Offset expandedChild,
      Offset bottomBar,
    }) result = _layout(constraints, (RenderBox child, BoxConstraints c) {
      child.layout(c, parentUsesSize: true);
      return child.size;
    });
    (_title.parentData! as _ColumnsParentData).offset = result.title;
    (_leftRest.parentData! as _ColumnsParentData).offset = result.leftRest;
    (_controls.parentData! as _ColumnsParentData).offset = result.controls;
    (_switchLayer.parentData! as _ColumnsParentData).offset =
        result.switchLayer;
    (_expandedChild.parentData! as _ColumnsParentData).offset =
        result.expandedChild;
    (_bottomBar.parentData! as _ColumnsParentData).offset = result.bottomBar;
    size = result.size;
  }

  double _intrinsicWidth(
      double height, double Function(RenderBox child) measure) {
    final double titleWidth = measure(_title);
    final double leftRestWidth = _hasLeftRest ? measure(_leftRest) : 0;
    final double leftWidth =
        titleWidth > leftRestWidth ? titleWidth : leftRestWidth;
    double result = leftWidth;
    if (_hasRight) {
      final double controlsWidth = _hasControls ? measure(_controls) : 0;
      final double switchWidth = _hasSwitchLayer ? measure(_switchLayer) : 0;
      final double rightWidth =
          controlsWidth > switchWidth ? controlsWidth : switchWidth;
      result = leftWidth + _gap + rightWidth;
    }
    // 展开内容整宽、底部行整宽（折叠避右列时更窄），
    // 固有宽取三者最大，与旧 Column 排法一致。
    if (_hasExpandedChild) {
      final double expandedWidth = measure(_expandedChild);
      if (expandedWidth > result) result = expandedWidth;
    }
    if (_hasBottomBar) {
      final double bottomWidth = measure(_bottomBar);
      if (bottomWidth > result) result = bottomWidth;
    }
    return result;
  }

  @override
  double computeMaxIntrinsicWidth(double height) => _intrinsicWidth(
      height, (RenderBox child) => child.getMaxIntrinsicWidth(height));

  @override
  double computeMinIntrinsicWidth(double height) => _intrinsicWidth(
      height, (RenderBox child) => child.getMinIntrinsicWidth(height));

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
