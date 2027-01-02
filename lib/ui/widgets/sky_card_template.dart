import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import 'card_style.dart';
import 'scroll_card.dart';

/// SkyLane 卡片标准模板（滚动卡三区规则，
/// 2027-01-02 用户定版；完整版见
/// docs/scroll-card-rules.md。滚动卡的右侧开关
/// 列绕排只属于主线，滚动卡不套用）。
///
/// 上区：标题靠左，调色板图标+展开靠右上，
/// 第一行等高（标题单行矮于锚点时在锚点高内
/// 居中；长标题换行不截断，锚点先收缩保标题
/// 最小宽，头部永不重叠）。属性行与卡内容左
/// 边缘对齐（与滚动屏同左线）满宽排，排满才
/// 换行、换行后仍左对齐；顶边距标题文字底边
/// 6dp（长标题按最后一行量）且不压 leading，
/// 取标题底边与 leading 底边较低者再加 6；
/// 属性与右上锚点同高区间时靠宽度避开锚点
/// 不重叠。没有属性不渲染不占位。
///
/// 中区：滚动屏整宽，不被任何开关挤窄。
/// [infoLines] 优先；没给时 [summary] 字段逐个
/// 转 [ScrollInfoLine]，[summaryWidget] 同理
/// （多子容器逐字段转行，单个自绘块退化为
/// 一行一块块滚动，不丢真实控件与键）。摘要
/// 防御不变：最多四事实、去重、状态只说一次
/// （[infoLines] 不受四字段上限）。默认上下
/// 滚动露设定行数、屏高固定，长行换行全文不裁切、
/// 续行滚入屏内不撑高；展开
/// 默认全显不滚，settings.expandScroll 开则
/// 展开也滚；settings.scrollEnabled 关时静止
/// 显示设定行数（showAll 则全显）。全部卡默认
/// 滚动、屏外停滚、单卡可停，由滚动屏组件与
/// 设置负责。hideSummaryWhenExpanded 的存量卡
/// 展开仍隐藏中区。展开内容整宽在中区下方。
///
/// 下区：历史、开关、更多同一行——历史左下，
/// 开关/按钮横排，更多汉字最右下。开关按
/// 序列从右往左填（序列第一个紧挨更多）；
/// 一行填不下的开关到上方行继续右往左排，
/// 满排再上一行，不收进「更多」逃避排布，
/// 也不与历史/更多分两行留大空白。只有
/// hiddenControls 主动取消展示的控件才进
/// 「更多」单（仍可操作）；无隐藏项、无原
/// moreAction 时不留「更多」。没有历史不占位，
/// hiddenControls 含 'history' 时历史进更多。
/// 展开/折叠下区位置与集合不变。
///
/// 按钮只保留文字：主操作/附加/移出等普通操作
/// 按钮不渲染图标（模板剥掉已知按钮类型的图标，
/// 图标型移出钮按其 tooltip 转文字钮；自绘控件
/// 内部图标模板拆不开，调用方须自备纯文字）；
/// 调色板/展开保留图标锚点，收藏/拖拽/主开关
/// 保留图标/开关形态，在下区横排参与序列。
///
/// 控件序列默认序（下区右往左同一条序列）：
/// 主开关→收藏→拖拽→状态→其余开关→主操作→
/// 附加→移出。编辑无论主操作还是附加都是纯
/// 文字「编辑」在下区横排，不藏更多。
/// controlOrder 定序时 [0] 最靠右（紧挨更多），
/// 依次往左、满排上一行继续，未列出的按默认
/// 序跟在后面。hiddenControls/controlOrder
/// 参数给了就覆盖 settings 对应字段（空集/
/// 空表 = 不隐藏/默认序），一键推荐经 settings
/// 注入的隐藏/定序照常生效。设置来源：
/// [scrollSettings] > [ScrollCardScope] > 默认。
/// 历史来源：[historyEntries] > scope。同一对象
/// 跨页一致由本模板层保证：各页只传字段与
/// 控件，不自设布局口径。旧 gap 参数保留兼容、
/// 明确废弃忽略。
///
/// Colours and type come from the ambient
/// [SkyPalette] / [AppText]. The fold capsule
/// matches `ProxyFoldCapsule`
/// (proxy_card_standard.dart) without importing it
/// (that file imports the card-style picker, which
/// imports this template — a direct import would
/// close a cycle).
class SkyCardTemplate extends StatefulWidget {
  /// 操作槽的高度上限：调色板/展开锚点与下区
  /// 开关/星标/把手/主操作/移出/「更多」/历史
  /// 都收进这一高，不被大按钮撑高。随系统字号
  /// 等比放大，大字不裁文字。
  static const double railSlotMaxHeight = 32;

  /// 控件之间的横间距（定版 8）：调色板与展开
  /// 锚点、下区行内开关、历史与开关同用。
  static const double controlSpacing = AppSpacing.sm;

  /// 调色板与展开胶囊之间的横间距（同
  /// [controlSpacing]）。
  static const double railSpacing = controlSpacing;

  /// 中区/展开内容与下区之间的竖间距
  /// （定版 10）；无下区时不占位。
  static const double actionBarTopGap = AppSpacing.s10;

  /// 旧每排上限已退役：下区按宽度满排换行、
  /// 无每排个数上限；保留常量兼容存量引用。
  static const int maxPerRow = 3;

  /// 下区行之间、展开内容与上方中区之间的
  /// 竖间距（定版 10）。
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

  /// 属性行：与卡内容左边缘对齐满宽排的徽标/
  /// 芯片行，顶边距标题文字底边 6dp 且不压
  /// leading（取两者较低者再加 6），左到右满排
  /// 换行、换行后仍左对齐；没有属性传 null，
  /// 不占位。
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
  /// controlOrder：[0] 排最右（紧挨更多），
  /// 依次往左、满排上一行继续；未列出的按默认序
  /// 跟在后面。
  final List<String>? controlOrder;

  /// 历史条目；null 时取 scope 的条目。非空且
  /// settings.historyEnabled 时下区左下出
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
  /// 下区横排开关。主开关请用 [mainSwitch]。
  final Widget? statusControl;

  /// 拖拽把手（图标控件），默认在主开关、
  /// 收藏之后参与下区横排顺序。
  final Widget? dragHandle;

  /// 主开关，控件序列默认第一（下区紧挨更多）。
  final Widget? mainSwitch;

  /// 其余开关，下区横排，默认排在状态之后；
  /// 与 [extraActions] 同属 'extra' 组
  /// （hiddenControls/controlOrder 一起管）。
  final List<Widget> switches;

  /// 主操作：每卡最常用那个（编辑/测速/更新/
  /// 连接），纯文字按钮，默认排在附加之前。
  final Widget? primaryAction;

  /// 附加操作，纯文字按钮，默认排在主操作之后；
  /// 装不下时到上方行继续排、不收进「更多」。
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

  /// 展开内容，整宽在中区下方；折叠时隐藏。
  /// 展开/折叠同一套
  /// 三区规则，下区位置不变。
  final Widget? child;

  @override
  State<SkyCardTemplate> createState() => _SkyCardTemplateState();
}

/// 控件序列的一个控件：id 管 hiddenControls/
/// controlOrder，label 进「更多」单，priority
/// 是默认序（小 = 序列靠前、下区越靠右）。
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
  /// 装不下到上方行继续排、不进单。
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

    // ---- 下区控件条目（priority 小 = 序列靠前） ----
    // 普通操作按钮只保留文字：主操作/附加/移出先剥图标。
    // 默认序列：主开关→收藏→拖拽（主开关后、收藏
    // 紧贴一带）→状态→其余开关→主操作→附加→移出。
    // 编辑在主操作/附加里都是纯文字参与下区横排。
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
    // controlOrder 定序：[0] 排最右（紧挨更多），
    // 依次往左、满排上一行继续；未列出的按默认序跟在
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
      // 隐藏项按控件序列序进单。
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

    // 标题字号/颜色读卡样式（SkyCard 下传的有效值）；
    // 无 SkyCard 祖先（plain 壳/隔离测试）用默认标题档。
    final CardTextStyleScope? textScope = CardTextStyleScope.of(context);
    final Widget titleRow = widget.titleWidget ??
        Text(
          widget.title,
          softWrap: true,
          style: AppText.of(context).sectionTitle().copyWith(
                fontWeight: FontWeight.w700,
                fontSize: textScope?.titleFontSize,
                color: textScope?.titleColor,
              ),
        );
    // 调色板/展开整组自然尺寸：旧排法两者各套
    // Flexible 等分锚点封顶宽，展开胶囊（自然宽
    // 约 64）被分到的半份挤小缩放，leading 越宽
    // （编辑态勾选列）封顶越小、胶囊越小，与浏览
    // 态同模板却大小不一致。整组 FittedBox 后封顶
    // 够自然宽就是自然尺寸，极窄卡才整组等比
    // 让位保标题，不溢出。
    final List<Widget> anchorParts = <Widget>[
      if (widget.palette != null && !paletteHidden) capSlot(widget.palette!),
      if (widget.expanded != null && !expandHidden)
        capSlot(_ExpandCapsule(
          key: widget.foldKey,
          expanded: isExpanded,
          onTap: widget.onExpansionChanged == null
              ? null
              : () => widget.onExpansionChanged!(!isExpanded),
        )),
    ];
    final Widget? anchors = anchorParts.isEmpty
        ? null
        : FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              // 调色板与展开胶囊高度不同，居中对齐使
              // 两者中心同高（第一行等高）。
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                for (int i = 0; i < anchorParts.length; i++) ...<Widget>[
                  if (i > 0) const SizedBox(width: SkyCardTemplate.railSpacing),
                  anchorParts[i],
                ],
              ],
            ),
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

    // 标题与锚点间距按标题字号一字算（×系统
    // 字号缩放），旧 gap/railGap 不参与。
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    double charGap(double fontSize) => scaler.scale(fontSize);

    final bool hasBottomControls = sequence.isNotEmpty || moreChild != null;
    return _ScrollCardLayout(
      // 存量定位键：有下区控件/历史时挂整卡，
      // 无控件无历史的卡不挂（不空占）。
      key: hasBottomControls || showHistoryButton
          ? const ValueKey<String>('sky-card-action-bar')
          : null,
      titleMinWidth: SkyCardTemplate.titleMinWidth * textScale,
      titleCharGap: charGap(widget.titleWidget != null
          ? AppType.subtitle
          : textScope?.titleFontSize ?? AppType.title),
      title: titleRow,
      leading: widget.leading,
      attribute: widget.attributeRow == null
          ? null
          : KeyedSubtree(
              key: const ValueKey<String>('sky-card-attribute-row'),
              // 属性字号：属性行是调用方自绘芯片，显式字号
              // 改不了，整行按 属性字号/默认副字号 等比缩放
              // 文字（整体字号已在卡内 scaler 里，不重复）。
              child: textScope == null ||
                      textScope.subtitleFontSize == AppType.bodySmall
                  ? widget.attributeRow!
                  : Builder(
                      builder: (BuildContext context) {
                        final MediaQueryData media = MediaQuery.of(context);
                        return MediaQuery(
                          data: media.copyWith(
                            textScaler: TextScaler.linear(
                              media.textScaler.scale(1) *
                                  textScope.subtitleFontSize /
                                  AppType.bodySmall,
                            ),
                          ),
                          child: widget.attributeRow!,
                        );
                      },
                    ),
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

/// 滚动卡三区布局：上区标题+属性、中区滚动
/// 屏整宽、下区历史/开关/更多同一行。
///
/// 子件固定槽位：标题、leading、属性、滚动屏/
/// 摘要、展开内容、历史、「更多」、调色板/展开
/// 锚点、控件序列。算法：
/// 1. 标题左、锚点右上（宽度封顶保标题最小宽，
///    头部不重叠），第一行等高。
/// 2. 属性与卡内容左边缘对齐满宽排，顶边取
///    标题底边与 leading 底边较低者再加 6dp；
///    与锚点同高区间时靠宽度避让。
/// 3. 滚动屏与展开内容整宽，不被开关挤窄。
/// 4. 下区：历史贴左、更多贴右，开关按序列
///    从右往左填同一行（序列第一个紧挨更多）；
///    填不下的到上方行继续右往左，满排再上
///    一行。卡高随内容，无撑高空白。
class _ScrollCardLayout extends MultiChildRenderObjectWidget {
  _ScrollCardLayout({
    super.key,
    required this.titleMinWidth,
    required this.titleCharGap,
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
      _RenderScrollCardLayout(
        titleMinWidth: titleMinWidth,
        titleCharGap: titleCharGap,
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
      BuildContext context, _RenderScrollCardLayout renderObject) {
    renderObject
      ..titleMinWidth = titleMinWidth
      ..titleCharGap = titleCharGap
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

class _ScrollParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderScrollCardLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ScrollParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _ScrollParentData> {
  _RenderScrollCardLayout({
    required double titleMinWidth,
    required double titleCharGap,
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
    if (child.parentData is! _ScrollParentData) {
      child.parentData = _ScrollParentData();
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
    final List<Offset> offsets =
        List<Offset>.filled(children.length, Offset.zero);

    // 滚动卡三区排布（2027-01-02 定版）：上区
    // 标题+属性、中区滚动屏整宽、下区历史/开关/
    // 更多同一行。开关不再排右侧列、不挤窄文字
    // 与滚动屏；流式卡的右列绕排只属于主线，
    // 滚动卡分支不套用。
    final Size leadingSize = _hasLeading
        ? layoutChild(leading, const BoxConstraints())
        : layoutChild(leading, const BoxConstraints());
    final double inset = _hasLeading ? leadingSize.width + AppSpacing.md : 0;

    // 无界宽（intrinsic 探询）：先量自然宽定卡宽，
    // 再按同一三区算法排，不崩、不无限。
    double width = constraints.maxWidth;
    Size? anchorsNatural;
    if (!width.isFinite) {
      anchorsNatural = _hasAnchors
          ? layoutChild(anchors, const BoxConstraints())
          : Size.zero;
      final Size titleNatural = layoutChild(title, const BoxConstraints());
      width = inset +
          titleNatural.width +
          (anchorsNatural.width > 0 ? _titleCharGap + anchorsNatural.width : 0);
      // 其余子件在下方按定宽正式量（title/anchors
      // 会按正式约束重量一次，dry/perform 均可）。
    }

    // ---- 上区：标题左、调色板/展开右上 ----
    final double reserve = inset + math.min(_titleMinWidth, width * 0.6);
    final double anchorCap = math.max(0, width - _titleCharGap - reserve);
    final Size anchorsSize = _hasAnchors
        ? layoutChild(anchors, BoxConstraints(maxWidth: anchorCap))
        : layoutChild(anchors, const BoxConstraints());
    final double titleWidth = math.max(
      0,
      width -
          inset -
          (anchorsSize.width > 0 ? _titleCharGap + anchorsSize.width : 0),
    );
    final Size titleSize =
        layoutChild(title, BoxConstraints(maxWidth: titleWidth));
    // 第一行等高：标题单行矮于锚点时在锚点高内
    // 居中；有 leading 时标题与 leading 顶对齐
    // （色条/图标与标题第一行同起）。
    final double titleTop = _hasLeading
        ? 0
        : math.max(0, (anchorsSize.height - titleSize.height) / 2);
    final double titleBottom = titleTop + titleSize.height;
    // 无属性时上区底边仍取标题/锚点/leading 三者
    // 最低处，中区不与任何一件重叠。
    final double headerHeight = math.max(
      math.max(titleBottom, anchorsSize.height),
      _hasLeading ? leadingSize.height : 0,
    );
    offsets[0] = Offset(inset, titleTop);
    offsets[1] = Offset.zero;
    offsets[7] = Offset(width - anchorsSize.width, 0);
    double y = headerHeight;

    // 属性与卡内容左边缘对齐（与滚动屏同左线）
    // 满宽排，排满才换行；顶边距标题文字底边
    // 6dp（长标题按最后一行量）且不压 leading
    // 图标/色条/状态点，取标题底边与 leading
    // 底边较低者再加 6（32 图标一行标题时顶边
    // 38，勾选框叠角溢出到 36 也不被盖；两行
    // 标题/色条/状态点不增高）。属性与右上锚点
    // 同高区间时宽度先避开锚点不重叠。
    if (_hasAttribute) {
      final double attributeTop = math.max(
            titleBottom,
            _hasLeading ? leadingSize.height : 0,
          ) +
          AppSpacing.s6;
      double attributeWidth = width;
      if (anchorsSize.width > 0 && attributeTop < anchorsSize.height) {
        attributeWidth = math.max(
          0,
          width - anchorsSize.width - SkyCardTemplate.controlSpacing,
        );
      }
      final Size attributeSize = layoutChild(
        attribute,
        BoxConstraints.tightFor(width: attributeWidth),
      );
      offsets[2] = Offset(0, attributeTop);
      // 中区整宽：底边取属性/锚点/leading 最低处，
      // 属性上提后中区不与锚点或 leading 重叠。
      y = math.max(
        attributeTop + attributeSize.height,
        math.max(
          anchorsSize.height,
          _hasLeading ? leadingSize.height : 0,
        ),
      );
    } else {
      layoutChild(attribute, const BoxConstraints());
    }

    // ---- 中区：滚动屏整宽 ----
    if (_hasMiddle) {
      y += AppSpacing.sm;
      final Size middleSize =
          layoutChild(middle, BoxConstraints.tightFor(width: width));
      offsets[3] = Offset(0, y);
      y += middleSize.height;
    } else {
      layoutChild(middle, const BoxConstraints());
    }

    // 展开内容整宽，位置在滚动屏下方、下区上方；
    // 展开/折叠下区位置与集合不变。
    if (_hasChild) {
      y += SkyCardTemplate.layerRowGap;
      final Size childSize =
          layoutChild(expandedChild, BoxConstraints.tightFor(width: width));
      offsets[4] = Offset(0, y);
      y += childSize.height;
    } else {
      layoutChild(expandedChild, const BoxConstraints());
    }

    // ---- 下区：历史左下、开关横排、更多最右下 ----
    final Size historySize = _hasHistory
        ? layoutChild(history, BoxConstraints(maxWidth: width))
        : layoutChild(history, const BoxConstraints());
    final Size moreSize = _hasMore
        ? layoutChild(more, BoxConstraints(maxWidth: width))
        : layoutChild(more, const BoxConstraints());
    final List<Size> controlSizes = <Size>[
      for (final RenderBox c in controls)
        layoutChild(c, BoxConstraints(maxWidth: width)),
    ];

    if (controls.isNotEmpty || _hasHistory || _hasMore) {
      y += SkyCardTemplate.actionBarTopGap;
      const double gap = SkyCardTemplate.controlSpacing;
      // 最后一行先留历史（左）与更多（右）的位置，
      // 开关按序列从右往左填（序列第一个紧挨
      // 更多）；填不下的开关到上方行继续右往左
      // 排，满排再上一行。历史/更多/开关尽量
      // 同一行，不再分两行留大空白。
      final double lastRowReserved =
          (_hasHistory ? historySize.width + gap : 0) +
              (_hasMore ? moreSize.width + gap : 0);
      final List<List<int>> rows = <List<int>>[<int>[]];
      double rowUsed = 0;
      for (int i = 0; i < controls.length; i++) {
        final double w = controlSizes[i].width;
        final double available =
            rows.length == 1 ? width - lastRowReserved : width;
        final double needed = (rows.last.isEmpty ? 0 : gap) + w;
        if (rows.last.isNotEmpty && rowUsed + needed > available + 0.5) {
          rows.add(<int>[]);
          rowUsed = 0;
        }
        // 单个开关宽过最后一行可用宽：独占上方一行
        // （整宽内右对齐），不挤历史/更多。
        if (rows.length == 1 &&
            rows.last.isEmpty &&
            w > width - lastRowReserved + 0.5 &&
            (_hasHistory || _hasMore)) {
          rows.add(<int>[]);
          rowUsed = 0;
        }
        rows.last.add(i);
        rowUsed += (rows.last.length > 1 ? gap : 0) + w;
      }
      // rows[0] 是最后一行，其余依次向上；渲染时
      // 从最上行排到最后一行。
      final List<double> rowHeights = <double>[
        for (int r = 0; r < rows.length; r++)
          math.max(
            r == 0
                ? math.max(
                    _hasHistory ? historySize.height : 0,
                    _hasMore ? moreSize.height : 0,
                  )
                : 0,
            rows[r].fold<double>(
              0,
              (double m, int i) => math.max(m, controlSizes[i].height),
            ),
          ),
      ];
      double rowY = y;
      for (int r = rows.length - 1; r >= 0; r--) {
        final double rowHeight = rowHeights[r];
        double x = width - (r == 0 && _hasMore ? moreSize.width + gap : 0);
        for (final int i in rows[r]) {
          x -= controlSizes[i].width;
          offsets[8 + i] =
              Offset(x, rowY + (rowHeight - controlSizes[i].height) / 2);
          x -= gap;
        }
        if (r == 0) {
          if (_hasHistory) {
            offsets[5] = Offset(0, rowY + (rowHeight - historySize.height) / 2);
          }
          if (_hasMore) {
            offsets[6] = Offset(width - moreSize.width,
                rowY + (rowHeight - moreSize.height) / 2);
          }
        }
        rowY += rowHeight + SkyCardTemplate.layerRowGap;
      }
      y = rowY - SkyCardTemplate.layerRowGap;
    }

    return (
      size: constraints.constrain(Size(width, y)),
      offsets: offsets,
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
      (children[i].parentData! as _ScrollParentData).offset = result.offsets[i];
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
                // 展开保留图标锚点（滚动卡定版）：箭头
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
