import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import 'card_style.dart';
import 'scroll_card.dart';

/// SkyLane 卡片标准模板（流式卡唯一规则，
/// 2027-01-02 用户最终定版；旧上中下三区/底部
/// 一排收纳/左右列规则全部作废，不再并行保留）。
///
/// 排布顺序：先排右侧开关，再排左侧文字。
/// 调色板/展开是右上图标锚点（标题左、锚点右，
/// 第一行等高：标题单行矮于锚点时在锚点高内
/// 居中，锚点顶与标题第一行顶齐平；长标题换行
/// 不截断，锚点先收缩保标题最小宽，头部永不
/// 重叠）。其余开关/按钮从展开（无展开时调色板，
/// 都没有时卡顶）正下方起依次向下排右侧列、
/// 右对齐；开关位置先定、不随文字换行变动。
/// 左侧文字（标题→属性→滚动屏/摘要→展开内容）
/// 从左到右排到距右侧开关一个中文字符才换行，
/// 没排完从左侧下一行继续；一字距按该块当前
/// 文字字号算（标题/属性/摘要/展开内容分别取
/// 其字号×系统字号缩放），旧 railGap 8–32
/// 可调间距不再决定文字-开关距离（[gap] 参数
/// 保留兼容、明确废弃忽略）。每块文字的可用宽
/// 按与其纵向跨度重叠的开关避让：块旁开关窄
/// 时文字可排得更靠右，块旁无开关时整宽排满；
/// 文字永不与开关重叠。
///
/// 属性紧接标题下，与标题文字左对齐（有
/// leading 图标时属性左边缘对齐标题文字左边缘，
/// 不对齐卡边、不缩进不居中），和文字一样从左
/// 到右依次排列、与开关保持一个中文字符间距，
/// 排不完下一行左到右且换行后仍左对齐；属性
/// 可满屏排满再换行（仍避开右侧开关一字距），
/// 没有属性不渲染不占位。
///
/// 开关多、文字少：文字结束后，剩余开关在最后
/// 一行文字下方从右往左续排（同一条序列接着排，
/// 先占最右、依次往左），满排后下一行继续从
/// 右往左；不收进「更多」逃避续排。超宽开关
/// （宽过卡内宽减一字距再减至少一字宽文字，
/// 见 docs/flow-card-rules.md 第 8 节）不进
/// 右列、改到续排区先占最右，后续窄开关仍可
/// 回右侧列（不 latch）。「更多」汉字是右下
/// 锚点、不在开关序列内，恒在最后一行最右；
/// 只有 hiddenControls 主动取消展示的控件才进
/// 「更多」单（仍可操作），装不下不再是进
/// 「更多」的理由。无隐藏项、无原 moreAction
/// 时不留「更多」。
///
/// 按钮只保留文字：主操作/附加/移出等普通操作
/// 按钮不渲染图标（模板剥掉已知按钮类型的图标，
/// 图标型移出钮按其 tooltip 转文字钮；自绘控件
/// 内部图标模板拆不开，调用方须自备纯文字）；
/// 调色板/展开保留图标锚点，收藏/拖拽为图标
/// 控件可保留图标，开关/状态原样。
///
/// 展开与折叠同一套规则：按钮/开关从展开按钮
/// 位置依次向下排右侧列，左侧展开文字结束后
/// 剩余开关在下面一行从右往左续排；展开不另设
/// 底部沉底/上提特例，折叠也不另设。
///
/// 中区滚动屏保留：[infoLines] 优先；没给时
/// [summary] 字段逐个转 [ScrollInfoLine]，
/// [summaryWidget] 同理（多子容器逐字段转行，
/// 单个自绘块退化为一行一块块滚动，不丢真实
/// 控件与键）。摘要防御不变：最多四事实、去重、
/// 状态只说一次（[infoLines] 不受四字段上限）。
/// 展开默认全显不滚、长文本换行全文可见，
/// settings.expandScroll 开则展开也滚且仍单行
/// 省略；settings.scrollEnabled 关时静止显示
/// 设定行数（showAll 则全显）。屏外停滚由滚动
/// 屏组件负责。hideSummaryWhenExpanded 的存量
/// 卡展开仍隐藏中区。
///
/// 历史保留滚动卡左下历史：与「更多」同在最后
/// 一行，历史贴左、「更多」贴右，中间不放开关
/// （续排在它们上方排完）；极窄同行放不下时
/// 历史上一行靠左、「更多」下一行靠右。
/// hiddenControls 含 'history' 时历史进「更多」。
///
/// 控件序列默认序（竖排自上而下、续排右往左
/// 同一条序列）：主开关→收藏→拖拽→状态→其余
/// 开关→主操作→附加→移出。编辑无论主操作还是
/// 附加都是纯文字「编辑」参与同一流式排布，
/// 不单独沉底、不藏更多；拖拽把手图标控件在
/// 主开关后、收藏紧贴一带参与右列顺序，文字
/// 绕排避开它一字距，文字结束后随剩余开关
/// 右往左续排，不沉底部。controlOrder 定序时
/// [0] 排最上（紧接展开下方），依次向下、再
/// 右往左续排，未列出的按默认序跟在后面。
/// hiddenControls/
/// controlOrder 参数给了就覆盖 settings 对应
/// 字段（空集/空表 = 不隐藏/默认序），一键推荐
/// 经 settings 注入的隐藏/定序照常生效。
/// 设置来源：[scrollSettings] > [ScrollCardScope]
/// > 默认。历史来源：[historyEntries] > scope。
/// 同一对象跨页一致由本模板层保证：各页只传
/// 字段与控件，不自设布局口径。
///
/// Colours and type come from the ambient
/// [SkyPalette] / [AppText]. The fold capsule
/// matches `ProxyFoldCapsule`
/// (proxy_card_standard.dart) without importing it
/// (that file imports the card-style picker, which
/// imports this template — a direct import would
/// close a cycle).
class SkyCardTemplate extends StatefulWidget {
  /// 操作槽的高度上限：调色板/展开锚点与流式
  /// 开关/星标/把手/主操作/移出/「更多」/历史
  /// 都收进这一高，不被大按钮撑高。随系统字号
  /// 等比放大，大字不裁文字。
  static const double railSlotMaxHeight = 32;

  /// 控件之间的横间距（定版 8）：调色板与展开
  /// 锚点、续排行内开关、历史与开关行同用。
  static const double controlSpacing = AppSpacing.sm;

  /// 调色板与展开胶囊之间的横间距（同
  /// [controlSpacing]）。
  static const double railSpacing = controlSpacing;

  /// 文字区与下方续排/历史行之间的竖间距
  /// （定版 10）；无续排无历史时不占位。
  static const double actionBarTopGap = AppSpacing.s10;

  /// 旧每排上限已退役：流式卡续排行按宽度满排
  /// 换行、无每排个数上限；保留常量兼容存量引用。
  static const int maxPerRow = 3;

  /// 右侧列开关之间、续排行之间、展开内容与
  /// 上方文字之间的竖间距（定版 10）。
  static const double layerRowGap = AppSpacing.s10;

  /// 展开/收起胶囊高（调色板 compact 钮同高并排）。
  static const double expandCapsuleHeight = 28;

  /// 摘要字段上限（定版四字段）：[summary] 与
  /// [summaryWidget] 同守（[infoLines] 不受限）。
  /// 超四字段、字段重复、或与开关/星标重复说
  /// 同一状态时，调试期断言暴露并打日志，
  /// release 模板先去重再截断到四字段才渲染；
  /// 日志只记丢弃个数、不记字段内容。
  static const int maxSummaryFields = 4;

  /// 摘要防御的纯逻辑入口（仅测试）：去重、去掉
  /// 与开关/星标重复的状态字段、截断到
  /// [maxSummaryFields]。
  @visibleForTesting
  static List<Widget> debugDefendSummaryFields(
    List<Widget> fields, {
    bool hasSwitch = false,
    bool hasFavorite = false,
  }) =>
      _defendSummaryFields(fields,
              hasSwitch: hasSwitch, hasFavorite: hasFavorite)
          .fields;

  /// [summaryWidget] 整块防御的纯逻辑入口（仅测试）。
  @visibleForTesting
  static Widget debugDefendSummaryWidget(
    Widget widget, {
    bool hasSwitch = false,
    bool hasFavorite = false,
  }) =>
      _defendSummaryWidget(widget,
              hasSwitch: hasSwitch, hasFavorite: hasFavorite)
          .widget;

  /// 含 [leading] 的标题区最小宽（随系统字号
  /// 放大、封顶卡宽 60%）：窄卡时右上调色板/
  /// 展开先收缩，标题区至少留这一宽换行，
  /// 国旗 + 长名不竖排、不截断。
  static const double titleMinWidth = 120;

  const SkyCardTemplate({
    super.key,
    required this.title,
    this.attributeRow,
    this.summary = const <Widget>[],
    this.infoLines,
    this.scrollSettings,
    this.hiddenControls,
    this.controlOrder,
    this.historyEntries,
    this.onHistoryTap,
    this.onClearHistory,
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

  /// 标题，完整显示不截断。[titleWidget] 非空时
  /// 改由它渲染标题（名称+徽标等真实字段），
  /// [title] 仍作语义名。
  final String title;

  /// 属性行：紧接标题下的徽标/芯片行，左边缘与
  /// 标题文字左边缘对齐（有 leading 时亦然），
  /// 左到右满排换行、换行后仍左对齐，右侧避开
  /// 开关一字距；没有属性传 null，不占位。
  final Widget? attributeRow;

  /// 摘要字段，最多四个、去重，状态只说一次；
  /// 没给 [infoLines] 时逐个转滚动屏信息行。
  final List<Widget> summary;

  /// 滚动屏信息行，优先于 [summary]/[summaryWidget]；
  /// 不受四字段上限（当前选中放第一行由调用方
  /// 保证）。null 表示由摘要退化生成；空列表
  /// 表示中区不渲染。
  final List<ScrollInfoLine>? infoLines;

  /// 滚动卡设置；null 时取 [ScrollCardScope]，
  /// 再没有取默认（滚动开、2 行、上下滚）。
  final ScrollCardSettings? scrollSettings;

  /// 取消展示的控件 id 集，给了就覆盖 settings
  /// 的 hiddenControls。id：palette/expand/
  /// mainSwitch/favorite/drag/status/history/
  /// primary/extra/remove；取消的控件进「更多」
  /// 单仍可操作，'more' 本身不可取消。
  final Set<String>? hiddenControls;

  /// 控件定序，给了就覆盖 settings 的
  /// controlOrder：[0] 排最上（紧接展开下方），
  /// 依次向下、再右往左续排；未列出的按默认序
  /// 跟在后面。
  final List<String>? controlOrder;

  /// 历史条目；null 时取 scope 的条目。非空且
  /// settings.historyEnabled 时文字区下方左下出
  /// 「历史」，否则不占位。
  final List<ScrollCardHistoryEntry>? historyEntries;

  /// 历史条目点按；null 时取 scope 的回调。
  final ValueChanged<ScrollCardHistoryEntry>? onHistoryTap;

  /// 清空历史回调，透传历史单。
  final VoidCallback? onClearHistory;

  /// 标题前的身份件（图标块 / 地区块等）。
  final Widget? leading;

  /// 标题整行替换；为空时用 [title] 文字渲染。
  final Widget? titleWidget;

  /// 摘要区整块替换；没给 [infoLines] 时退化为
  /// 滚动屏行/块（见类注释），字段仍最多四个。
  final Widget? summaryWidget;

  /// 右上：调色板（单独设画布）。
  final Widget? palette;

  /// 右上：展开状态；null 表示不可展开，不占位。
  final bool? expanded;
  final ValueChanged<bool>? onExpansionChanged;

  /// 收藏（星标，图标控件），默认紧贴主开关后。
  final Widget? favoriteAction;

  /// 状态指示（选中勾/已指定等，不是开关），
  /// 流式开关列。主开关请用 [mainSwitch]。
  final Widget? statusControl;

  /// 拖拽把手（图标控件），默认在主开关后、
  /// 收藏紧贴一带参与右列顺序；文字绕排避开
  /// 它一字距，文字结束后随剩余开关续排。
  final Widget? dragHandle;

  /// 主开关，流式序列默认第一（展开正下方）。
  final Widget? mainSwitch;

  /// 其余开关，流式开关列，默认排在状态之后；
  /// 与 [extraActions] 同属 'extra' 组
  /// （hiddenControls/controlOrder 一起管）。
  final List<Widget> switches;

  /// 主操作：每卡最常用那个（编辑/测速/更新/
  /// 连接），纯文字按钮，默认排在附加之前。
  final Widget? primaryAction;

  /// 附加操作，纯文字按钮，默认排在主操作之后；
  /// 装不下时右往左续排、不收进「更多」。
  final List<Widget> extraActions;

  /// 移出，纯文字按钮，默认排在序列最后。
  final Widget? removeAction;

  /// 「更多」入口（次要低频操作菜单/回调），
  /// 汉字右下锚点，不在开关序列内，恒在最后
  /// 一行最右。有隐藏控件时模板接管点按打开
  /// 「更多」单，原入口也在单里；没给但有隐藏
  /// 项时模板自备「更多」按钮；无隐藏项直达。
  final Widget? moreAction;

  /// 已废弃：文字与开关间距定死一个中文字符
  /// （按当前文字字号算），旧 railGap 8–32
  /// 可调间距不再决定距离；参数保留只为存量
  /// 调用方兼容，传入值忽略。
  final double gap;

  /// 展开胶囊的键（测试定位/存量键复用）。
  final Key? foldKey;

  /// 展开内容已含摘要字段时展开隐藏中区，
  /// 状态只说一次；默认展开中区全显。
  final bool hideSummaryWhenExpanded;

  /// 展开内容，左侧展开文字区（避开右侧开关
  /// 一字距）；折叠时隐藏。展开/折叠同一套
  /// 流式规则，不另设沉底/上提。
  final Widget? child;

  @override
  State<SkyCardTemplate> createState() => _SkyCardTemplateState();
}

/// 流式序列的一个控件：id 管 hiddenControls/
/// controlOrder，label 进「更多」单，priority
/// 是默认序（小 = 序列靠前、竖排靠上）。
class _ControlEntry {
  const _ControlEntry(this.id, this.label, this.widget, this.priority);
  final String id;
  final String label;
  final Widget widget;
  final int priority;
}

/// 「更多」收纳单的一项。
class _MoreItem {
  const _MoreItem(this.id, this.label, this.child);
  final String id;
  final String label;
  final Widget child;
}

class _SkyCardTemplateState extends State<SkyCardTemplate> {
  /// 最近一次 build 的「更多」单素材，点按时组装：
  /// 只有 hiddenControls 主动取消展示的控件进单，
  /// 装不下续排、不进单。
  List<_MoreItem> _lastHiddenItems = const <_MoreItem>[];
  List<ScrollCardHistoryEntry> _lastHistoryEntries =
      const <ScrollCardHistoryEntry>[];
  ValueChanged<ScrollCardHistoryEntry>? _lastOnHistoryTap;

  void _openHistory() {
    showScrollCardHistorySheet(
      context,
      entries: _lastHistoryEntries,
      onClear: widget.onClearHistory,
      onTapEntry: _lastOnHistoryTap,
    );
  }

  void _openMoreSheet() {
    final List<_MoreItem> items = <_MoreItem>[
      ..._lastHiddenItems,
      if (widget.moreAction != null)
        _MoreItem('more', '更多操作', widget.moreAction!),
    ];
    if (items.isEmpty) return;
    showModalBottomSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) => SafeArea(
        child: Padding(
          key: const ValueKey<String>('sky-card-more-sheet'),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      sheetContext.pick('更多', 'More'),
                      style: AppText.of(sheetContext)
                          .sectionTitle()
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey<String>('sky-card-more-close'),
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    child: Text(sheetContext.pick('关闭', 'Close')),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  for (int i = 0; i < items.length; i++)
                    Column(
                      key: ValueKey<String>(
                          'sky-card-more-item-${items[i].id}-$i'),
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          sheetContext.tr(items[i].label),
                          style: AppText.of(sheetContext).caption(),
                        ),
                        const SizedBox(height: AppSpacing.xxs),
                        items[i].child,
                      ],
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _historyButton({bool inSheet = false}) {
    return Semantics(
      button: true,
      label: context.pick('历史', 'History'),
      child: Material(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: InkWell(
          key: ValueKey<String>(
              inSheet ? 'sky-card-history-in-more' : 'sky-card-history'),
          onTap: () {
            if (inSheet) Navigator.of(context).pop();
            _openHistory();
          },
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: Container(
            constraints: const BoxConstraints(
                minHeight: SkyCardTemplate.expandCapsuleHeight),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.s10,
              vertical: AppSpacing.xxs,
            ),
            decoration: BoxDecoration(
              border: Border.all(color: context.palette.border),
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  context.pick('历史', 'History'),
                  style: AppText.of(context)
                      .caption()
                      .copyWith(fontWeight: FontWeight.w700),
                ),
                if (_lastHistoryEntries.length > 1) ...<Widget>[
                  const SizedBox(width: AppSpacing.xs),
                  Text(
                    '${_lastHistoryEntries.length}',
                    style: AppText.of(context).caption(),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _synthesizedMoreButton() {
    return Semantics(
      button: true,
      label: context.pick('更多', 'More'),
      child: Material(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: InkWell(
          key: const ValueKey<String>('sky-card-more-button'),
          onTap: _openMoreSheet,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: Container(
            constraints: const BoxConstraints(
                minHeight: SkyCardTemplate.railSlotMaxHeight),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.s10,
              vertical: AppSpacing.xxs,
            ),
            decoration: BoxDecoration(
              border: Border.all(color: context.palette.border),
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Center(
              widthFactor: 1,
              child: Text(
                context.pick('更多', 'More'),
                maxLines: 1,
                softWrap: false,
                style: AppText.of(context).caption().copyWith(
                      fontWeight: FontWeight.w700,
                      color: context.palette.textSecondary,
                    ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ScrollCardScope? scope =
        context.dependOnInheritedWidgetOfExactType<ScrollCardScope>();
    final ScrollCardSettings settings =
        widget.scrollSettings ?? scope?.settings ?? const ScrollCardSettings();
    final Set<String> hidden = widget.hiddenControls ?? settings.hiddenControls;
    final List<String> order = widget.controlOrder ?? settings.controlOrder;
    final bool isExpanded = widget.expanded ?? true;
    final bool hasSwitch =
        widget.mainSwitch != null || widget.switches.isNotEmpty;

    // 摘要防御（最多四事实、去重、状态只说一次）：
    // 调试期断言+日志暴露调用方超限，release
    // 直接用防御后的字段。日志只记丢弃个数。
    void reportSummaryDefense(int dropped, String what) {
      if (dropped == 0) return;
      debugPrint('SkyCardTemplate 摘要防御：$what 丢弃 $dropped 个'
          '超四/重复字段，release 已去重截断到 '
          '${SkyCardTemplate.maxSummaryFields} 字段，请修正调用方');
      assert(
        dropped == 0,
        '摘要最多四字段且不重复、状态只说一次（$what 丢弃 $dropped 个）',
      );
    }

    // ---- 中区素材：infoLines 优先，摘要退化 ----
    final bool showMiddle = !(widget.hideSummaryWhenExpanded && isExpanded);
    List<ScrollInfoLine>? infoLines;
    List<Widget>? infoBlocks;
    bool summaryKeyRetainedInBlocks = false;
    if (showMiddle && widget.infoLines != null) {
      infoLines = widget.infoLines;
    } else if (showMiddle && widget.summaryWidget != null) {
      final ({Widget widget, int dropped}) defended = _defendSummaryWidget(
        widget.summaryWidget!,
        hasSwitch: hasSwitch,
        hasFavorite: widget.favoriteAction != null,
      );
      reportSummaryDefense(defended.dropped, 'summaryWidget');
      final List<Widget>? fields = _summaryWidgetFields(defended.widget);
      if (fields != null && fields.every(_hasSummaryText)) {
        infoLines = <ScrollInfoLine>[
          for (final Widget f in fields) _lineFromField(f),
        ];
      } else {
        infoBlocks = fields ?? <Widget>[defended.widget];
        summaryKeyRetainedInBlocks = fields == null;
      }
    } else if (showMiddle && widget.summary.isNotEmpty) {
      final ({List<Widget> fields, int dropped}) defended =
          _defendSummaryFields(
        widget.summary,
        hasSwitch: hasSwitch,
        hasFavorite: widget.favoriteAction != null,
      );
      reportSummaryDefense(defended.dropped, 'summary');
      if (defended.fields.every(_hasSummaryText)) {
        infoLines = <ScrollInfoLine>[
          for (final Widget f in defended.fields) _lineFromField(f),
        ];
      } else {
        infoBlocks = defended.fields;
      }
    }

    // ---- 历史 ----
    final List<ScrollCardHistoryEntry> historyEntries = widget.historyEntries ??
        scope?.historyEntries ??
        const <ScrollCardHistoryEntry>[];
    _lastHistoryEntries = historyEntries;
    _lastOnHistoryTap = widget.onHistoryTap ?? scope?.onHistoryTap;
    final bool hasHistory =
        settings.historyEnabled && historyEntries.isNotEmpty;
    final bool historyHidden = hasHistory && hidden.contains('history');
    final bool showHistoryButton = hasHistory && !historyHidden;

    // ---- 流式控件条目（priority 小 = 序列靠前） ----
    // 普通操作按钮只保留文字：主操作/附加/移出先剥图标。
    // 默认序列：主开关→收藏→拖拽（主开关后、收藏
    // 紧贴一带）→状态→其余开关→主操作→附加→移出。
    // 编辑在主操作/附加里都是纯文字参与同一流式排布。
    final List<_ControlEntry> allEntries = <_ControlEntry>[
      if (widget.mainSwitch != null)
        _ControlEntry('mainSwitch', '主开关', widget.mainSwitch!, 0),
      if (widget.favoriteAction != null)
        _ControlEntry('favorite', '收藏', widget.favoriteAction!, 1),
      if (widget.dragHandle != null)
        _ControlEntry('drag', '拖拽', widget.dragHandle!, 2),
      if (widget.statusControl != null)
        _ControlEntry('status', '状态', widget.statusControl!, 3),
      for (int i = 0; i < widget.switches.length; i++)
        _ControlEntry('extra', '其余开关', widget.switches[i], 4),
      if (widget.primaryAction != null)
        _ControlEntry(
            'primary', '主操作', _textOnlyButton(widget.primaryAction!), 5),
      for (int i = 0; i < widget.extraActions.length; i++)
        _ControlEntry(
            'extra', '附加操作', _textOnlyButton(widget.extraActions[i]), 6),
      if (widget.removeAction != null)
        _ControlEntry('remove', '移出', _textOnlyButton(widget.removeAction!), 7),
    ];
    // controlOrder 定序：[0] 排最上（紧接展开下方），
    // 依次向下、再右往左续排；未列出的按默认序跟在
    // 后面。同 id 组内按默认序（其余开关在附加前），
    // 再按原序稳定。
    final List<int> indexed = <int>[
      for (int i = 0; i < allEntries.length; i++) i,
    ];
    int orderRank(_ControlEntry e) {
      final int at = order.indexOf(e.id);
      return at >= 0 ? at : order.length + e.priority;
    }

    indexed.sort((int a, int b) {
      final int byRank =
          orderRank(allEntries[a]).compareTo(orderRank(allEntries[b]));
      if (byRank != 0) return byRank;
      final int byPriority =
          allEntries[a].priority.compareTo(allEntries[b].priority);
      return byPriority != 0 ? byPriority : a.compareTo(b);
    });
    final List<_ControlEntry> sorted = <_ControlEntry>[
      for (final int i in indexed) allEntries[i],
    ];
    final List<_ControlEntry> sequence = <_ControlEntry>[
      for (final _ControlEntry e in sorted)
        if (!hidden.contains(e.id)) e,
    ];

    // ---- 隐藏项进「更多」单（主动取消展示才进） ----
    final bool paletteHidden =
        widget.palette != null && hidden.contains('palette');
    final bool expandHidden =
        widget.expanded != null && hidden.contains('expand');
    _lastHiddenItems = <_MoreItem>[
      // 隐藏项按流式序列序进单。
      for (final _ControlEntry e in sorted)
        if (hidden.contains(e.id)) _MoreItem(e.id, e.label, e.widget),
      if (historyHidden)
        _MoreItem('history', '历史', _historyButton(inSheet: true)),
      if (paletteHidden) _MoreItem('palette', '调色板', widget.palette!),
      if (expandHidden)
        _MoreItem(
          'expand',
          isExpanded ? '收起' : '展开',
          FilledButton.tonal(
            key: const ValueKey<String>('sky-card-expand-in-more'),
            onPressed: widget.onExpansionChanged == null
                ? null
                : () {
                    Navigator.of(context).pop();
                    widget.onExpansionChanged!(!isExpanded);
                  },
            child: Text(context.pick(
                isExpanded ? '收起' : '展开', isExpanded ? 'Collapse' : 'Expand')),
          ),
        ),
    ];

    // ---- 锚点与控件槽 ----
    final double textScale =
        MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6);
    final double slotCap = SkyCardTemplate.railSlotMaxHeight * textScale;
    Widget capSlot(Widget slot) => ConstrainedBox(
          constraints: BoxConstraints(maxHeight: slotCap),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: slot,
          ),
        );

    final Widget titleRow = widget.titleWidget ??
        Text(
          widget.title,
          softWrap: true,
          style: AppText.of(context)
              .sectionTitle()
              .copyWith(fontWeight: FontWeight.w700),
        );
    // 调色板/展开都可收缩：窄卡锚点封顶保标题
    // 最小宽时两者等比让位，头部永不重叠、不溢出。
    final List<Widget> anchorParts = <Widget>[
      if (widget.palette != null && !paletteHidden)
        Flexible(child: capSlot(widget.palette!)),
      if (widget.expanded != null && !expandHidden)
        Flexible(
          child: capSlot(_ExpandCapsule(
            key: widget.foldKey,
            expanded: isExpanded,
            onTap: widget.onExpansionChanged == null
                ? null
                : () => widget.onExpansionChanged!(!isExpanded),
          )),
        ),
    ];
    final Widget? anchors = anchorParts.isEmpty
        ? null
        : LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final double spacing =
                  constraints.maxWidth < SkyCardTemplate.railSpacing * 3
                      ? 0
                      : SkyCardTemplate.railSpacing;
              return Row(
                mainAxisSize: MainAxisSize.min,
                // 调色板与展开胶囊高度不同，居中对齐使
                // 两者中心同高（第一行等高）。
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  for (int i = 0; i < anchorParts.length; i++) ...<Widget>[
                    if (i > 0) SizedBox(width: spacing),
                    anchorParts[i],
                  ],
                ],
              );
            },
          );

    // ---- 中区滚动屏 ----
    Widget? middle;
    final bool screenExpanded = isExpanded && !settings.expandScroll;
    if (infoLines != null && infoLines.isNotEmpty) {
      final List<ScrollInfoLine> effectiveLines =
          !settings.scrollEnabled && !screenExpanded && !settings.showAll
              ? infoLines.take(math.max(1, settings.lines)).toList()
              : infoLines;
      middle = ScrollInfoScreen(
        lines: effectiveLines,
        settings: settings,
        expanded: screenExpanded,
      );
    } else if (infoBlocks != null && infoBlocks.isNotEmpty) {
      middle = _SummaryBlockScreen(
        blocks: infoBlocks,
        settings: settings,
        expanded: screenExpanded,
      );
    }
    if (middle != null &&
        widget.infoLines == null &&
        !summaryKeyRetainedInBlocks &&
        widget.summaryWidget?.key != null) {
      middle = KeyedSubtree(key: widget.summaryWidget!.key!, child: middle);
    }

    // ---- 「更多」右下锚点：有隐藏项才接管/自备 ----
    final bool hasOriginalMore = widget.moreAction != null;
    final bool interceptMore = _lastHiddenItems.isNotEmpty;
    final Widget? moreChild = hasOriginalMore
        ? interceptMore
            ? GestureDetector(
                key: const ValueKey<String>('sky-card-more-intercept'),
                behavior: HitTestBehavior.opaque,
                onTap: _openMoreSheet,
                child: IgnorePointer(child: capSlot(widget.moreAction!)),
              )
            : capSlot(widget.moreAction!)
        : interceptMore
            ? capSlot(_synthesizedMoreButton())
            : null;

    // 一字距按各块当前文字字号算（×系统字号缩放），
    // 旧 gap/railGap 不参与。
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    double charGap(double fontSize) => scaler.scale(fontSize);

    final bool hasFlowControls = sequence.isNotEmpty || moreChild != null;
    return _FlowCardLayout(
      // 存量定位键：有流式控件/历史时挂整卡流式区，
      // 无控件无历史的卡不挂（不空占）。
      key: hasFlowControls || showHistoryButton
          ? const ValueKey<String>('sky-card-action-bar')
          : null,
      titleMinWidth: SkyCardTemplate.titleMinWidth * textScale,
      titleCharGap: charGap(
          widget.titleWidget != null ? AppType.subtitle : AppType.title),
      attributeCharGap: charGap(AppType.caption),
      middleCharGap: charGap(
          settings.infoContentSize ?? ScrollCardSettings.defaultContentSize),
      childCharGap: charGap(AppType.body),
      title: titleRow,
      leading: widget.leading,
      attribute: widget.attributeRow == null
          ? null
          : KeyedSubtree(
              key: const ValueKey<String>('sky-card-attribute-row'),
              child: widget.attributeRow!,
            ),
      middle: middle,
      expandedChild: widget.child != null && isExpanded ? widget.child : null,
      history: showHistoryButton ? capSlot(_historyButton()) : null,
      more: moreChild,
      anchors: anchors,
      controls: <Widget>[
        for (final _ControlEntry e in sequence) capSlot(e.widget),
      ],
    );
  }
}

/// 普通操作按钮只保留文字：剥掉已知按钮类型的
/// 图标（Filled/Outlined/Text/ElevatedButton 的
/// .icon 形态与 Row 内图标），图标型按钮
/// （IconButton）按 tooltip 转文字钮。自绘控件
/// 内部拆不开，原样返回——调用方须自备纯文字
/// （存量主操作/附加按钮已是纯文字）。收藏/拖拽/
/// 调色板/展开/开关/状态不走这里，图标保留。
Widget _textOnlyButton(Widget widget) {
  if (widget is IconButton) {
    final String label = widget.tooltip ?? '操作';
    return Tooltip(
      message: label,
      child: OutlinedButton(
        key: widget.key,
        onPressed: widget.onPressed,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, SkyCardTemplate.railSlotMaxHeight),
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s10),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: Text(label, maxLines: 1, softWrap: false),
      ),
    );
  }
  if (widget is FilledButton) {
    return FilledButton(
      key: widget.key,
      onPressed: widget.onPressed,
      onLongPress: widget.onLongPress,
      style: widget.style,
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      clipBehavior: widget.clipBehavior,
      statesController: widget.statesController,
      child: _buttonLabel(widget),
    );
  }
  if (widget is OutlinedButton) {
    return OutlinedButton(
      key: widget.key,
      onPressed: widget.onPressed,
      onLongPress: widget.onLongPress,
      style: widget.style,
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      clipBehavior: widget.clipBehavior,
      statesController: widget.statesController,
      child: _buttonLabel(widget),
    );
  }
  if (widget is TextButton) {
    return TextButton(
      key: widget.key,
      onPressed: widget.onPressed,
      onLongPress: widget.onLongPress,
      style: widget.style,
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      clipBehavior: widget.clipBehavior,
      statesController: widget.statesController,
      child: _buttonLabel(widget),
    );
  }
  if (widget is ElevatedButton) {
    return ElevatedButton(
      key: widget.key,
      onPressed: widget.onPressed,
      onLongPress: widget.onLongPress,
      style: widget.style,
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      clipBehavior: widget.clipBehavior,
      statesController: widget.statesController,
      child: _buttonLabel(widget),
    );
  }
  return widget;
}

/// 按钮文字内容：普通形态取 child 剥图标；
/// .icon 形态 child 为空、图标与文字在私有
/// 子类的 icon/label 字段里，取 label 剥图标。
Widget _buttonLabel(ButtonStyleButton widget) {
  final Widget? child = widget.child;
  if (child != null) return _stripButtonIcons(child);
  try {
    final Widget? label = (widget as dynamic).label as Widget?;
    if (label != null) return _stripButtonIcons(label);
  } catch (_) {
    // 无 label 字段的按钮形态：退化为空文字钮。
  }
  return const SizedBox.shrink();
}

/// 按钮内容剥图标：Icon 去掉，图标旁的间距件
/// 一并去掉，其余（文字/进度等）原样保留。
Widget _stripButtonIcons(Widget widget) {
  if (widget is Icon) return const SizedBox.shrink();
  final List<Widget>? children = switch (widget) {
    Flex(:final children) => children,
    Wrap(:final children) => children,
    _ => null,
  };
  if (children != null) {
    final bool hasIcon = children.any((Widget c) => c is Icon);
    final List<Widget> kept = <Widget>[
      for (final Widget child in children)
        if (child is! Icon &&
            !(hasIcon && child is SizedBox && child.child == null))
          _stripButtonIcons(child),
    ];
    if (kept.length == 1) return kept.single;
    return switch (widget) {
      Row(
        :final key,
        :final mainAxisAlignment,
        :final mainAxisSize,
        :final crossAxisAlignment,
        :final textDirection,
        :final verticalDirection,
        :final textBaseline,
        :final spacing
      ) =>
        Row(
          key: key,
          mainAxisAlignment: mainAxisAlignment,
          mainAxisSize: mainAxisSize,
          crossAxisAlignment: crossAxisAlignment,
          textDirection: textDirection,
          verticalDirection: verticalDirection,
          textBaseline: textBaseline,
          spacing: spacing,
          children: kept,
        ),
      Column(
        :final key,
        :final mainAxisAlignment,
        :final mainAxisSize,
        :final crossAxisAlignment,
        :final textDirection,
        :final verticalDirection,
        :final textBaseline,
        :final spacing
      ) =>
        Column(
          key: key,
          mainAxisAlignment: mainAxisAlignment,
          mainAxisSize: mainAxisSize,
          crossAxisAlignment: crossAxisAlignment,
          textDirection: textDirection,
          verticalDirection: verticalDirection,
          textBaseline: textBaseline,
          spacing: spacing,
          children: kept,
        ),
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
          children: kept,
        ),
      _ => widget,
    };
  }
  final Widget? child = _singleChildOf(widget);
  if (child != null && _containsIcon(child)) {
    return _rebuildSummaryWrapper(widget, _stripButtonIcons(child));
  }
  // .icon 形态的私有子件（_FilledButtonWithIconChild
  // 等）带 label/icon 字段：只取 label。
  try {
    final Widget? label = (widget as dynamic).label as Widget?;
    if (label != null) return _stripButtonIcons(label);
  } catch (_) {
    // 无 label 字段：原样返回。
  }
  return widget;
}

bool _containsIcon(Widget widget) {
  if (widget is Icon) return true;
  final List<Widget>? children = switch (widget) {
    Flex(:final children) => children,
    Wrap(:final children) => children,
    _ => null,
  };
  if (children != null) return children.any(_containsIcon);
  final Widget? child = _singleChildOf(widget);
  return child != null && _containsIcon(child);
}

/// 字段是否有可提取文案（转信息行用）。
bool _hasSummaryText(Widget field) {
  final String? text = _summaryFieldText(field);
  return text != null && text.trim().isNotEmpty;
}

/// 摘要字段转信息行：文案首词是短中文标签
/// （当前/成员/匹配…）时拆标题/内容，否则
/// 整段作内容、标题留空。
ScrollInfoLine _lineFromField(Widget field) {
  final String text =
      (_summaryFieldText(field) ?? '').replaceAll('\u0001', ' · ').trim();
  final RegExpMatch? match =
      RegExp(r'^([\u4e00-\u9fff]{1,6})[：:\s]+(.+)$').firstMatch(text);
  if (match != null) {
    return ScrollInfoLine(label: match.group(1)!, value: match.group(2)!);
  }
  return ScrollInfoLine(label: '', value: text);
}

/// summaryWidget 多子容器的直接字段（穿透单子
/// 包装、跳过间距件）；单个自绘块返回 null。
List<Widget>? _summaryWidgetFields(Widget widget) {
  final List<Widget>? children = switch (widget) {
    Flex(:final children) => children,
    Wrap(:final children) => children,
    _ => null,
  };
  if (children != null) {
    return <Widget>[
      for (final Widget child in children)
        if (!_isSummarySpacer(child)) child,
    ];
  }
  final Widget? child = _singleChildOf(widget);
  if (child == null) return null;
  return _summaryWidgetFields(child);
}

/// 块滚动区里剥掉 Flex/Stack 父数据包装
/// （Expanded/Flexible/Positioned 原本是摘要
/// 容器子件，搬进块区会 ParentData 报错）。
Widget _unwrapFlexChild(Widget widget) => switch (widget) {
      Flexible(:final child) => _unwrapFlexChild(child),
      Positioned(:final child) => _unwrapFlexChild(child),
      _ => widget,
    };

/// 摘要自绘块的退化滚动区：一行一块，按
/// settings 行数/间隔/模式轮换；展开全显
/// （expandScroll 时展开也轮换）、scrollEnabled
/// 关静止显示设定行数、按住暂停、减弱动态/
/// 不可见（TickerMode 关）不滚。信息行走
/// [ScrollInfoScreen]，这里只兜自绘块不丢控件。
class _SummaryBlockScreen extends StatefulWidget {
  const _SummaryBlockScreen({
    required this.blocks,
    required this.settings,
    required this.expanded,
  });

  final List<Widget> blocks;
  final ScrollCardSettings settings;

  /// 展开且不滚（模板已按 expandScroll 折算）。
  final bool expanded;

  @override
  State<_SummaryBlockScreen> createState() => _SummaryBlockScreenState();
}

class _SummaryBlockScreenState extends State<_SummaryBlockScreen> {
  int _start = 0;
  Timer? _timer;
  bool _pressed = false;
  final Map<int, double> _heights = <int, double>{};
  double? _reservedHeight;

  int get _visibleCount {
    final ScrollCardSettings s = widget.settings;
    if (widget.expanded || s.showAll) return widget.blocks.length;
    if (s.mode == ScrollCardMode.horizontal) return 1;
    return math.min(math.max(1, s.lines), widget.blocks.length);
  }

  bool get _rotates =>
      widget.settings.scrollEnabled &&
      !widget.expanded &&
      !widget.settings.showAll &&
      widget.blocks.length > _visibleCount;

  @override
  void initState() {
    super.initState();
    _restartTimer();
  }

  @override
  void didUpdateWidget(_SummaryBlockScreen old) {
    super.didUpdateWidget(old);
    if (old.blocks.length != widget.blocks.length ||
        old.settings != widget.settings ||
        old.expanded != widget.expanded) {
      _start = 0;
      _heights.clear();
      _reservedHeight = null;
      _restartTimer();
    }
  }

  void _restartTimer() {
    _timer?.cancel();
    _timer = null;
    if (!_rotates) return;
    final double seconds =
        (widget.settings.intervalSeconds / math.max(0.1, widget.settings.speed))
            .clamp(0.5, 60)
            .toDouble();
    _timer = Timer.periodic(
      Duration(milliseconds: (seconds * 1000).round()),
      (_) {
        if (!mounted || _pressed) return;
        if (!TickerMode.of(context)) return;
        if (MediaQuery.disableAnimationsOf(context)) return;
        setState(() => _start = (_start + 1) % widget.blocks.length);
      },
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _onBlockSize(int index, Size size) {
    if (_heights[index] == size.height) return;
    _heights[index] = size.height;
    final List<double> sorted = _heights.values.toList()
      ..sort((double a, double b) => b.compareTo(a));
    final double reserved = sorted
        .take(math.min(_visibleCount, sorted.length))
        .fold(0.0, (double a, double b) => a + b);
    if (_reservedHeight == reserved) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _reservedHeight != reserved) {
        setState(() => _reservedHeight = reserved);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final int count = widget.blocks.length;
    final int visible = _visibleCount;
    final List<int> window = <int>[
      for (int i = 0; i < visible; i++) (_start + i) % count,
    ];
    final Widget column = Column(
      key: ValueKey<String>('scroll-block-window-$_start'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (int i = 0; i < window.length; i++)
          KeyedSubtree(
            key: ValueKey<String>('scroll-info-line-$i'),
            child: _MeasureSize(
              onSize: (Size size) => _onBlockSize(window[i], size),
              child: Align(
                alignment: Alignment.centerLeft,
                child: _unwrapFlexChild(widget.blocks[window[i]]),
              ),
            ),
          ),
      ],
    );
    final Widget animated = _rotates
        ? AnimatedSwitcher(
            duration: const Duration(milliseconds: 320),
            transitionBuilder: (Widget child, Animation<double> animation) {
              return switch (widget.settings.mode) {
                ScrollCardMode.fade =>
                  FadeTransition(opacity: animation, child: child),
                ScrollCardMode.flip => AnimatedBuilder(
                    animation: animation,
                    builder: (BuildContext context, Widget? c) => Transform(
                      alignment: Alignment.center,
                      transform: Matrix4.identity()
                        ..setEntry(3, 2, 0.001)
                        ..rotateX((1 - animation.value) * math.pi / 2),
                      child: c,
                    ),
                    child: child,
                  ),
                ScrollCardMode.horizontal => SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0.25, 0),
                      end: Offset.zero,
                    ).animate(animation),
                    child: FadeTransition(opacity: animation, child: child),
                  ),
                ScrollCardMode.vertical => SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0, 0.35),
                      end: Offset.zero,
                    ).animate(animation),
                    child: FadeTransition(opacity: animation, child: child),
                  ),
              };
            },
            child: column,
          )
        : column;
    final Widget body = _reservedHeight != null && visible < count
        ? SizedBox(
            height: _reservedHeight,
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.topLeft,
                maxHeight: double.infinity,
                child: animated,
              ),
            ),
          )
        : animated;
    return Listener(
      onPointerDown: (_) => _pressed = true,
      onPointerUp: (_) => _pressed = false,
      onPointerCancel: (_) => _pressed = false,
      child: Container(
        key: const ValueKey<String>('scroll-info-screen'),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.s10, vertical: AppSpacing.s6),
        decoration: BoxDecoration(
          color: context.palette.surfaceMuted,
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: body,
      ),
    );
  }
}

/// 尺寸回调包装（块高测量用；不用 GlobalKey，
/// AnimatedSwitcher 过渡期新旧窗口同块双份
/// 不会重复键报错）。
class _MeasureSize extends SingleChildRenderObjectWidget {
  const _MeasureSize({required this.onSize, required super.child});

  final ValueChanged<Size> onSize;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureSize(onSize);

  @override
  void updateRenderObject(
      BuildContext context, _RenderMeasureSize renderObject) {
    renderObject.onSize = onSize;
  }
}

class _RenderMeasureSize extends RenderProxyBox {
  _RenderMeasureSize(this.onSize);

  ValueChanged<Size> onSize;
  Size? _reported;

  @override
  void performLayout() {
    super.performLayout();
    if (_reported != size) {
      _reported = size;
      onSize(size);
    }
  }
}

/// 流式卡布局：先排右侧开关，再排左侧文字。
///
/// 子件固定槽位：标题、leading、属性、滚动屏/
/// 摘要、展开内容、历史、「更多」、调色板/展开
/// 锚点、控件序列。算法：
/// 1. 锚点右上，宽度封顶保标题最小宽（头部不
///    重叠）；控件按自然宽量，超宽（宽过卡内宽
///    减一字距再减至少一字宽文字）不进右列、改
///    续排先占最右，后续窄开关仍回右列。
/// 2. 其余控件从锚点正下方依次向下排右列、右
///    对齐，位置先定、不随文字换行变动。
/// 3. 左侧文字块逐块排：可用宽按与该块纵向跨度
///    重叠的开关避让（块右缘距开关一个中文字符，
///    字号各块分别算），块旁开关窄则排得更靠右、
///    无开关则整宽排满；文字永不与开关重叠。
/// 4. 右列控件底边超出文字底边的转入续排，
///    文字按剩余右列重排至不动点（开关只出不进，
///    必终止）；续排同一条序列从右往左排（先占
///    最右、依次往左），满排下一行继续右往左。
/// 5. 历史/「更多」最后一行锚点：历史贴左、
///    「更多」贴右，中间不放开关；极窄同行放不
///    下时历史上一行靠左、「更多」下一行靠右。
class _FlowCardLayout extends MultiChildRenderObjectWidget {
  _FlowCardLayout({
    super.key,
    required this.titleMinWidth,
    required this.titleCharGap,
    required this.attributeCharGap,
    required this.middleCharGap,
    required this.childCharGap,
    required Widget title,
    required Widget? leading,
    required Widget? attribute,
    required Widget? middle,
    required Widget? expandedChild,
    required Widget? history,
    required Widget? more,
    required Widget? anchors,
    required List<Widget> controls,
  })  : hasLeading = leading != null,
        hasAttribute = attribute != null,
        hasMiddle = middle != null,
        hasChild = expandedChild != null,
        hasHistory = history != null,
        hasMore = more != null,
        hasAnchors = anchors != null,
        controlCount = controls.length,
        super(children: <Widget>[
          title,
          leading ?? const SizedBox.shrink(),
          attribute ?? const SizedBox.shrink(),
          middle ?? const SizedBox.shrink(),
          expandedChild ?? const SizedBox.shrink(),
          history ?? const SizedBox.shrink(),
          more ?? const SizedBox.shrink(),
          anchors ?? const SizedBox.shrink(),
          ...controls,
        ]);

  final double titleMinWidth;
  final double titleCharGap;
  final double attributeCharGap;
  final double middleCharGap;
  final double childCharGap;
  final bool hasLeading;
  final bool hasAttribute;
  final bool hasMiddle;
  final bool hasChild;
  final bool hasHistory;
  final bool hasMore;
  final bool hasAnchors;
  final int controlCount;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFlowCardLayout(
        titleMinWidth: titleMinWidth,
        titleCharGap: titleCharGap,
        attributeCharGap: attributeCharGap,
        middleCharGap: middleCharGap,
        childCharGap: childCharGap,
        hasLeading: hasLeading,
        hasAttribute: hasAttribute,
        hasMiddle: hasMiddle,
        hasChild: hasChild,
        hasHistory: hasHistory,
        hasMore: hasMore,
        hasAnchors: hasAnchors,
        controlCount: controlCount,
      );

  @override
  void updateRenderObject(
      BuildContext context, _RenderFlowCardLayout renderObject) {
    renderObject
      ..titleMinWidth = titleMinWidth
      ..titleCharGap = titleCharGap
      ..attributeCharGap = attributeCharGap
      ..middleCharGap = middleCharGap
      ..childCharGap = childCharGap
      ..hasLeading = hasLeading
      ..hasAttribute = hasAttribute
      ..hasMiddle = hasMiddle
      ..hasChild = hasChild
      ..hasHistory = hasHistory
      ..hasMore = hasMore
      ..hasAnchors = hasAnchors
      ..controlCount = controlCount;
  }
}

class _FlowParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderFlowCardLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _FlowParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _FlowParentData> {
  _RenderFlowCardLayout({
    required double titleMinWidth,
    required double titleCharGap,
    required double attributeCharGap,
    required double middleCharGap,
    required double childCharGap,
    required bool hasLeading,
    required bool hasAttribute,
    required bool hasMiddle,
    required bool hasChild,
    required bool hasHistory,
    required bool hasMore,
    required bool hasAnchors,
    required int controlCount,
  })  : _titleMinWidth = titleMinWidth,
        _titleCharGap = titleCharGap,
        _attributeCharGap = attributeCharGap,
        _middleCharGap = middleCharGap,
        _childCharGap = childCharGap,
        _hasLeading = hasLeading,
        _hasAttribute = hasAttribute,
        _hasMiddle = hasMiddle,
        _hasChild = hasChild,
        _hasHistory = hasHistory,
        _hasMore = hasMore,
        _hasAnchors = hasAnchors,
        _controlCount = controlCount;

  double _titleMinWidth;
  set titleMinWidth(double value) {
    if (_titleMinWidth == value) return;
    _titleMinWidth = value;
    markNeedsLayout();
  }

  double _titleCharGap;
  set titleCharGap(double value) {
    if (_titleCharGap == value) return;
    _titleCharGap = value;
    markNeedsLayout();
  }

  double _attributeCharGap;
  set attributeCharGap(double value) {
    if (_attributeCharGap == value) return;
    _attributeCharGap = value;
    markNeedsLayout();
  }

  double _middleCharGap;
  set middleCharGap(double value) {
    if (_middleCharGap == value) return;
    _middleCharGap = value;
    markNeedsLayout();
  }

  double _childCharGap;
  set childCharGap(double value) {
    if (_childCharGap == value) return;
    _childCharGap = value;
    markNeedsLayout();
  }

  bool _hasLeading;
  set hasLeading(bool value) {
    if (_hasLeading == value) return;
    _hasLeading = value;
    markNeedsLayout();
  }

  bool _hasAttribute;
  set hasAttribute(bool value) {
    if (_hasAttribute == value) return;
    _hasAttribute = value;
    markNeedsLayout();
  }

  bool _hasMiddle;
  set hasMiddle(bool value) {
    if (_hasMiddle == value) return;
    _hasMiddle = value;
    markNeedsLayout();
  }

  bool _hasChild;
  set hasChild(bool value) {
    if (_hasChild == value) return;
    _hasChild = value;
    markNeedsLayout();
  }

  bool _hasHistory;
  set hasHistory(bool value) {
    if (_hasHistory == value) return;
    _hasHistory = value;
    markNeedsLayout();
  }

  bool _hasMore;
  set hasMore(bool value) {
    if (_hasMore == value) return;
    _hasMore = value;
    markNeedsLayout();
  }

  bool _hasAnchors;
  set hasAnchors(bool value) {
    if (_hasAnchors == value) return;
    _hasAnchors = value;
    markNeedsLayout();
  }

  int _controlCount;
  set controlCount(int value) {
    if (_controlCount == value) return;
    _controlCount = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _FlowParentData) {
      child.parentData = _FlowParentData();
    }
  }

  List<RenderBox> get _children {
    final List<RenderBox> result = <RenderBox>[];
    RenderBox? child = firstChild;
    while (child != null) {
      result.add(child);
      child = childAfter(child);
    }
    return result;
  }

  ({Size size, List<Offset> offsets}) _layout(
    BoxConstraints constraints,
    Size Function(RenderBox child, BoxConstraints constraints) layoutChild,
  ) {
    final List<RenderBox> children = _children;
    final RenderBox title = children[0];
    final RenderBox leading = children[1];
    final RenderBox attribute = children[2];
    final RenderBox middle = children[3];
    final RenderBox expandedChild = children[4];
    final RenderBox history = children[5];
    final RenderBox more = children[6];
    final RenderBox anchors = children[7];
    final List<RenderBox> controls = children.sublist(8);
    final double width = constraints.maxWidth;

    if (!width.isFinite) {
      // 无界宽（intrinsic 探询）：文字自然宽、开关
      // 右列，不崩、不无限。
      final Size titleSize = layoutChild(title, const BoxConstraints());
      final Size leadingSize = layoutChild(leading, const BoxConstraints());
      final double inset = _hasLeading ? leadingSize.width + AppSpacing.md : 0;
      final Size attributeSize = layoutChild(attribute, const BoxConstraints());
      final Size middleSize = layoutChild(middle, const BoxConstraints());
      final Size childSize = layoutChild(expandedChild, const BoxConstraints());
      final Size historySize = layoutChild(history, const BoxConstraints());
      final Size moreSize = layoutChild(more, const BoxConstraints());
      final Size anchorsSize = layoutChild(anchors, const BoxConstraints());
      final List<Size> controlSizes = <Size>[
        for (final RenderBox c in controls)
          layoutChild(c, const BoxConstraints()),
      ];
      double textWidth = inset + titleSize.width;
      if (inset + attributeSize.width > textWidth) {
        textWidth = inset + attributeSize.width;
      }
      for (final Size s in <Size>[middleSize, childSize]) {
        if (s.width > textWidth) textWidth = s.width;
      }
      double rightWidth = anchorsSize.width;
      for (final Size s in controlSizes) {
        if (s.width > rightWidth) rightWidth = s.width;
      }
      final double totalWidth =
          textWidth + (rightWidth > 0 ? _titleCharGap + rightWidth : 0);
      final List<Offset> offsets =
          List<Offset>.filled(children.length, Offset.zero);
      double y = 0;
      offsets[0] = Offset(inset, 0);
      offsets[1] = Offset.zero;
      y += math.max(titleSize.height, leadingSize.height);
      if (_hasAttribute) {
        y += AppSpacing.s6;
        offsets[2] = Offset(inset, y);
        y += attributeSize.height;
      }
      if (_hasMiddle) {
        y += AppSpacing.sm;
        offsets[3] = Offset(0, y);
        y += middleSize.height;
      }
      if (_hasChild) {
        y += SkyCardTemplate.layerRowGap;
        offsets[4] = Offset(0, y);
        y += childSize.height;
      }
      double height = y;
      offsets[7] = Offset(totalWidth - anchorsSize.width, 0);
      double controlY =
          _hasAnchors ? anchorsSize.height + SkyCardTemplate.layerRowGap : 0;
      for (int i = 0; i < controls.length; i++) {
        offsets[8 + i] = Offset(totalWidth - controlSizes[i].width, controlY);
        controlY += controlSizes[i].height + SkyCardTemplate.layerRowGap;
      }
      if (controls.isNotEmpty) {
        final double columnBottom = controlY - SkyCardTemplate.layerRowGap;
        if (columnBottom > height) height = columnBottom;
      }
      if (anchorsSize.height > height) height = anchorsSize.height;
      if (_hasHistory || _hasMore) {
        final double rowY = height + SkyCardTemplate.actionBarTopGap;
        final double rowHeight = math.max(historySize.height, moreSize.height);
        if (_hasHistory) {
          offsets[5] = Offset(0, rowY + (rowHeight - historySize.height) / 2);
        }
        if (_hasMore) {
          offsets[6] = Offset(totalWidth - moreSize.width,
              rowY + (rowHeight - moreSize.height) / 2);
        }
        height = rowY + rowHeight;
      }
      return (
        size: constraints.constrain(Size(totalWidth, height)),
        offsets: offsets,
      );
    }

    // leading 先量：标题文字与属性左边缘同在
    // inset 处（属性与标题左对齐，不对齐卡边）。
    final Size leadingSize = _hasLeading
        ? layoutChild(leading, BoxConstraints(maxWidth: width))
        : layoutChild(leading, const BoxConstraints());
    final double inset = _hasLeading ? leadingSize.width + AppSpacing.md : 0;
    // ---- 先排右侧开关 ----
    final double reserve = inset + math.min(_titleMinWidth, width * 0.6);
    final double anchorCap = math.max(0, width - _titleCharGap - reserve);
    final Size anchorsSize = _hasAnchors
        ? layoutChild(anchors, BoxConstraints(maxWidth: anchorCap))
        : layoutChild(anchors, const BoxConstraints());
    final List<Size> controlSizes = <Size>[
      for (final RenderBox c in controls)
        layoutChild(c, BoxConstraints(maxWidth: width)),
    ];
    final Size historySize = _hasHistory
        ? layoutChild(history, BoxConstraints(maxWidth: width))
        : layoutChild(history, const BoxConstraints());
    final Size moreSize = _hasMore
        ? layoutChild(more, BoxConstraints(maxWidth: width))
        : layoutChild(more, const BoxConstraints());
    // 超宽：宽过卡内宽减一字距再减至少一字宽文字
    // 时不进右列（定版文档第 8 节），改续排。
    final List<bool> superWide = <bool>[
      for (final Size s in controlSizes)
        s.width > width - _middleCharGap * 2 + 0.5,
    ];
    // 右列位置先定：超宽跳过（改续排先占最右），
    // 后续窄开关回右列顶上，不留空位、不 latch。
    final List<Offset?> columnOffsets =
        List<Offset?>.filled(controls.length, null);
    double columnY =
        _hasAnchors ? anchorsSize.height + SkyCardTemplate.layerRowGap : 0;
    for (int i = 0; i < controls.length; i++) {
      if (superWide[i]) continue;
      columnOffsets[i] = Offset(width - controlSizes[i].width, columnY);
      columnY += controlSizes[i].height + SkyCardTemplate.layerRowGap;
    }

    // ---- 再排左侧文字（不动点：右列只出不进） ----
    Set<int> retained = <int>{
      for (int i = 0; i < controls.length; i++)
        if (!superWide[i]) i,
    };
    List<Offset> textOffsets = List<Offset>.filled(5, Offset.zero);
    double textBottom = 0;
    for (int round = 0; round <= controls.length; round++) {
      final List<Rect> obstacles = <Rect>[
        if (_hasAnchors)
          Rect.fromLTWH(width - anchorsSize.width, 0, anchorsSize.width,
              anchorsSize.height),
        for (final int i in retained)
          Rect.fromLTWH(columnOffsets[i]!.dx, columnOffsets[i]!.dy,
              controlSizes[i].width, controlSizes[i].height),
      ];

      // 一块文字：可用宽按重叠开关避让一字距，
      // 窄了变高、可能跨到更多开关，迭代至稳定。
      ({Size size, double top}) layoutBlock(
        RenderBox block,
        double y,
        double charGap, {
        required bool tightWidth,
        bool isTitle = false,
        double x = 0,
      }) {
        double blockWidth = math.max(0, width - x);
        Size size = Size.zero;
        double top = y;
        for (int iter = 0; iter < 8; iter++) {
          size = layoutChild(
            block,
            tightWidth
                ? BoxConstraints.tightFor(width: blockWidth)
                : BoxConstraints(maxWidth: blockWidth),
          );
          // 第一行等高：无 leading 且标题矮于锚点时
          // 标题在锚点高内居中；有 leading 时标题与
          // leading 顶对齐。
          top = isTitle && !_hasLeading && size.height < anchorsSize.height
              ? (anchorsSize.height - size.height) / 2
              : y;
          double allowed = width;
          for (final Rect obstacle in obstacles) {
            final bool overlaps = obstacle.top < top + size.height - 0.5 &&
                obstacle.bottom > top + 0.5;
            if (overlaps) {
              allowed = math.min(allowed, obstacle.left - charGap);
            }
          }
          allowed = allowed.clamp(0, width);
          if (x + size.width <= allowed + 0.5) break;
          blockWidth = math.max(0, allowed - x);
        }
        return (size: size, top: top);
      }

      final ({Size size, double top}) titleBlock = layoutBlock(
          title, 0, _titleCharGap,
          tightWidth: false, isTitle: true, x: inset);
      textOffsets[0] = Offset(inset, titleBlock.top);
      textOffsets[1] = Offset(0, titleBlock.top);
      double bottom =
          titleBlock.top + math.max(titleBlock.size.height, leadingSize.height);
      if (_hasAttribute) {
        // 属性左边缘与标题文字左边缘对齐，满排
        // 换行后仍左对齐，右侧避开关一字距。
        final ({Size size, double top}) block = layoutBlock(
            attribute, bottom + AppSpacing.s6, _attributeCharGap,
            tightWidth: true, x: inset);
        textOffsets[2] = Offset(inset, block.top);
        bottom = block.top + block.size.height;
      } else {
        layoutChild(attribute, const BoxConstraints());
      }
      if (_hasMiddle) {
        final ({Size size, double top}) block = layoutBlock(
            middle, bottom + AppSpacing.sm, _middleCharGap,
            tightWidth: true);
        textOffsets[3] = Offset(0, block.top);
        bottom = block.top + block.size.height;
      } else {
        layoutChild(middle, const BoxConstraints());
      }
      if (_hasChild) {
        final ({Size size, double top}) block = layoutBlock(
            expandedChild, bottom + SkyCardTemplate.layerRowGap, _childCharGap,
            tightWidth: true);
        textOffsets[4] = Offset(0, block.top);
        bottom = block.top + block.size.height;
      } else {
        layoutChild(expandedChild, const BoxConstraints());
      }
      textBottom = bottom;

      final Set<int> next = <int>{
        for (final int i in retained)
          if (columnOffsets[i]!.dy + controlSizes[i].height <= textBottom + 0.5)
            i,
      };
      if (next.length == retained.length) break;
      retained = next;
    }

    // ---- 剩余开关右往左续排 + 历史/更多最后一行 ----
    final List<Offset> controlOffsets =
        List<Offset>.filled(controls.length, Offset.zero);
    double retainedBottom = 0;
    for (final int i in retained) {
      controlOffsets[i] = columnOffsets[i]!;
      final double bottom = columnOffsets[i]!.dy + controlSizes[i].height;
      if (bottom > retainedBottom) retainedBottom = bottom;
    }
    final List<int> remaining = <int>[
      for (int i = 0; i < controls.length; i++)
        if (!retained.contains(i)) i,
    ];
    double height =
        math.max(textBottom, math.max(anchorsSize.height, retainedBottom));
    if (remaining.isNotEmpty) {
      double rowTop = textBottom + SkyCardTemplate.actionBarTopGap;
      if (_hasAnchors) {
        rowTop =
            math.max(rowTop, anchorsSize.height + SkyCardTemplate.layerRowGap);
      }
      // 同一条序列从右往左续排：先占最右、依次往
      // 左，满排下一行继续右往左。超宽开关先占
      // 最右，同排剩余够放下一个才继续往左。
      final List<List<int>> rows = <List<int>>[];
      int index = 0;
      while (index < remaining.length) {
        final List<int> row = <int>[];
        double rowWidth = 0;
        while (index < remaining.length) {
          final int i = remaining[index];
          final double w = controlSizes[i].width;
          if (row.isNotEmpty &&
              rowWidth + SkyCardTemplate.controlSpacing + w > width + 0.5) {
            break;
          }
          rowWidth += (row.isEmpty ? 0 : SkyCardTemplate.controlSpacing) + w;
          row.add(i);
          index++;
        }
        rows.add(row);
      }
      double y = rowTop;
      for (final List<int> row in rows) {
        double rowHeight = 0;
        for (final int i in row) {
          rowHeight = math.max(rowHeight, controlSizes[i].height);
        }
        double x = width;
        for (final int i in row) {
          x -= controlSizes[i].width;
          controlOffsets[i] =
              Offset(x, y + (rowHeight - controlSizes[i].height) / 2);
          x -= SkyCardTemplate.controlSpacing;
        }
        y += rowHeight + SkyCardTemplate.layerRowGap;
      }
      height = math.max(height, y - SkyCardTemplate.layerRowGap);
    }
    // 历史/「更多」最后一行锚点：历史贴左、更多
    // 贴右，中间不放开关；极窄同行放不下时历史
    // 上一行靠左、更多下一行靠右，保证更多最右下。
    Offset historyOffset = Offset.zero;
    Offset moreOffset = Offset.zero;
    if (_hasHistory || _hasMore) {
      final double rowY = height + SkyCardTemplate.actionBarTopGap;
      final bool shareRow = !_hasHistory ||
          !_hasMore ||
          historySize.width + SkyCardTemplate.controlSpacing + moreSize.width <=
              width + 0.5;
      if (shareRow) {
        final double rowHeight = math.max(_hasHistory ? historySize.height : 0,
            _hasMore ? moreSize.height : 0);
        if (_hasHistory) {
          historyOffset =
              Offset(0, rowY + (rowHeight - historySize.height) / 2);
        }
        if (_hasMore) {
          moreOffset = Offset(
              width - moreSize.width, rowY + (rowHeight - moreSize.height) / 2);
        }
        height = rowY + rowHeight;
      } else {
        historyOffset = Offset(0, rowY);
        final double moreY =
            rowY + historySize.height + SkyCardTemplate.layerRowGap;
        moreOffset = Offset(width - moreSize.width, moreY);
        height = moreY + moreSize.height;
      }
    }

    return (
      size: constraints.constrain(Size(width, height)),
      offsets: <Offset>[
        textOffsets[0],
        textOffsets[1],
        textOffsets[2],
        textOffsets[3],
        textOffsets[4],
        historyOffset,
        moreOffset,
        Offset(width - anchorsSize.width, 0),
        ...controlOffsets,
      ],
    );
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    try {
      return _layout(constraints,
          (RenderBox c, BoxConstraints cc) => c.getDryLayout(cc)).size;
    } on FlutterError {
      // 滚动屏内含 LayoutBuilder，不支持 dry layout；
      // intrinsic 探询退化为约束宽、零高，不崩。
      return constraints.constrain(
          Size(constraints.maxWidth.isFinite ? constraints.maxWidth : 0, 0));
    }
  }

  @override
  void performLayout() {
    final result = _layout(constraints, (RenderBox c, BoxConstraints cc) {
      c.layout(cc, parentUsesSize: true);
      return c.size;
    });
    final List<RenderBox> children = _children;
    for (int i = 0; i < children.length; i++) {
      (children[i].parentData! as _FlowParentData).offset = result.offsets[i];
    }
    size = result.size;
  }

  @override
  double computeMaxIntrinsicWidth(double height) =>
      computeDryLayout(const BoxConstraints()).width;

  @override
  double computeMinIntrinsicWidth(double height) =>
      computeMaxIntrinsicWidth(height);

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
      children.map(_summaryFieldText).whereType<String>().join('\u0001'),
    _ => null,
  };
}

/// 展开/收起胶囊（文字+箭头图标锚点）：与
/// `ProxyFoldCapsule` 同一样式（见类注释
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
                const SizedBox(width: AppSpacing.xs),
                // 展开保留图标锚点（流式卡定版）：箭头
                // 随展开状态转半圈，减弱动态时直达。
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
