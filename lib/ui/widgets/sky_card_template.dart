import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../app/app_theme.dart';
import '../../app/l10n.dart';
import 'card_style.dart';

/// 开关角色声明：模板在 build 前就要知道角色排序，
/// 所以角色必须挂在 widget 本身上，不能只在 build
/// 里包一层标记（模板看不见）。
abstract interface class FlowRoleWidget {
  FlowControlRole get flowRole;
}

/// 给开关打角色标记（编辑/测速/更新/换节点等），模板
/// 按角色默认顺序与排序方式排布；未标记的按槽位序。
class FlowControlMark extends StatelessWidget implements FlowRoleWidget {
  const FlowControlMark({super.key, required this.role, required this.child});
  final FlowControlRole role;
  final Widget child;
  @override
  FlowControlRole get flowRole => role;
  @override
  Widget build(BuildContext context) => child;
}

/// 流式卡标准模板（实验分支 experiment/flow-card）。
///
/// 文字优先、开关适应：标题左，调色板+展开右上固定锚点
/// （不参与排序）；属性行紧跟标题；开关从展开正下方
/// 开始，默认右侧一列从上到下（主开关第一，收藏/拖拽
/// 显示时紧贴它前面成头部行），文字与开关留一个汉字
/// 间距；文字排完后余下开关在文字下方整行排、靠右
/// 对齐，放不下换下一行仍靠右。折叠与展开同一套排法，
/// 没有底部操作条、没有展开沉底特例；展开内容整宽排在
/// 文字与开关之后。开关宽随文字、同层等高；缺项顶上
/// 不留空位；「更多」汉字恒排最后落最右下，只剩一项
/// 时由调用方去掉更多。摘要最多四事实、状态只说一次；
/// 说明默认流式排满、可切一行一项（卡样式设置）。
/// 排序可选默认/按大小/按频率/自定义，频率点击只计数、
/// 重开页面才重排。
class SkyCardTemplate extends StatefulWidget {
  static const double railSlotMaxHeight = 32;
  static const double controlSpacing = AppSpacing.sm;
  static const double railSpacing = controlSpacing;
  static const double actionBarTopGap = AppSpacing.s10;

  /// 旧每排三个上限已退役，保留常量兼容旧引用。
  static const int maxPerRow = 3;
  static const double layerRowGap = AppSpacing.s10;
  static const double expandCapsuleHeight = 28;
  static const int maxSummaryFields = 4;

  @visibleForTesting
  static List<Widget> debugDefendSummaryFields(
    List<Widget> fields, {
    bool hasSwitch = false,
    bool hasFavorite = false,
  }) =>
      _defendSummaryFields(fields,
              hasSwitch: hasSwitch, hasFavorite: hasFavorite)
          .fields;

  @visibleForTesting
  static Widget debugDefendSummaryWidget(
    Widget widget, {
    bool hasSwitch = false,
    bool hasFavorite = false,
  }) =>
      _defendSummaryWidget(widget,
              hasSwitch: hasSwitch, hasFavorite: hasFavorite)
          .widget;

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

  final String title;
  final Widget? attributeRow;
  final List<Widget> summary;
  final Widget? leading;
  final Widget? titleWidget;
  final Widget? summaryWidget;
  final Widget? palette;
  final bool? expanded;
  final ValueChanged<bool>? onExpansionChanged;
  final Widget? favoriteAction;
  final Widget? statusControl;
  final Widget? dragHandle;
  final Widget? mainSwitch;
  final List<Widget> switches;
  final Widget? primaryAction;
  final List<Widget> extraActions;
  final Widget? removeAction;
  final Widget? moreAction;

  /// 已退役：文字与开关间距定死一个汉字，此参数忽略，
  /// 保留只为旧调用方兼容。
  final double gap;
  final Key? foldKey;
  final bool hideSummaryWhenExpanded;
  final Widget? child;

  @override
  State<SkyCardTemplate> createState() => _SkyCardTemplateState();
}

class _FlowControl {
  const _FlowControl(this.role, this.widget, this.index,
      {this.isHead = false, this.isMore = false});
  final FlowControlRole role;
  final Widget widget;
  final int index;
  final bool isHead;
  final bool isMore;
}

class _SkyCardTemplateState extends State<SkyCardTemplate> {
  Map<String, int>? _usageSnapshot;

  @override
  Widget build(BuildContext context) {
    final SkyCardTemplate w = widget;
    final FlowCardScope? scope = FlowCardScope.of(context);
    final FlowControlSort sort =
        scope?.style.flowSort ?? FlowControlSort.defaultOrder;
    final FlowTextLayout textLayout =
        scope?.style.flowTextLayout ?? FlowTextLayout.flow;
    final List<FlowControlRole> customOrder =
        scope?.style.flowOrder ?? FlowControlRole.defaultOrder;
    if (sort == FlowControlSort.byFrequency) {
      _usageSnapshot ??= Map<String, int>.of(scope?.usageCounts ?? const {});
    } else {
      _usageSnapshot = null;
    }
    final bool isExpanded = w.expanded ?? true;
    final bool hasSwitch = w.mainSwitch != null || w.switches.isNotEmpty;
    void reportSummaryDefense(int dropped, String what) {
      if (dropped == 0) return;
      debugPrint('SkyCardTemplate 摘要防御：$what 丢弃 $dropped 个'
          '超四/重复字段，release 已去重截断到 '
          '${SkyCardTemplate.maxSummaryFields} 字段，请修正调用方');
      assert(dropped == 0, '摘要最多四字段且不重复、状态只说一次（$what 丢弃 $dropped 个）');
    }

    final Widget titleRow = w.titleWidget ??
        Text(
          w.title,
          softWrap: true,
          style: AppText.of(context)
              .sectionTitle()
              .copyWith(fontWeight: FontWeight.w700),
        );
    final Widget titleWithLeading = w.leading == null
        ? titleRow
        : Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              w.leading!,
              const SizedBox(width: AppSpacing.md),
              Flexible(child: titleRow),
            ],
          );
    final bool showSummary = !(w.hideSummaryWhenExpanded && isExpanded) &&
        (w.summaryWidget != null || w.summary.isNotEmpty);
    Widget? summaryContent;
    if (showSummary && w.summaryWidget != null) {
      final defended = _defendSummaryWidget(w.summaryWidget!,
          hasSwitch: hasSwitch, hasFavorite: w.favoriteAction != null);
      reportSummaryDefense(defended.dropped, 'summaryWidget');
      summaryContent = defended.widget;
    } else if (showSummary) {
      final defended = _defendSummaryFields(w.summary,
          hasSwitch: hasSwitch, hasFavorite: w.favoriteAction != null);
      reportSummaryDefense(defended.dropped, 'summary');
      summaryContent = defended.fields.isEmpty
          ? null
          : DefaultTextStyle(
              style: AppText.of(context).bodySmall(),
              child: IconTheme(
                data: IconThemeData(color: context.palette.textMuted, size: 18),
                child: textLayout == FlowTextLayout.lines
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          for (int i = 0; i < defended.fields.length; i++) ...[
                            if (i > 0) const SizedBox(height: AppSpacing.xs),
                            defended.fields[i],
                          ],
                        ],
                      )
                    : Wrap(
                        spacing: AppSpacing.s7,
                        runSpacing: AppSpacing.xs,
                        children: defended.fields,
                      ),
              ),
            );
    }

    final double textScale =
        MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6);
    final double slotCap = SkyCardTemplate.railSlotMaxHeight * textScale;
    // 一个汉字间距：正文字号 14 随系统字号缩放。
    final double gap = 14 * textScale;

    Widget capSlot(Widget slot, FlowControlRole role) {
      Widget inner = ConstrainedBox(
        constraints: BoxConstraints(maxHeight: slotCap),
        child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: slot),
      );
      if (scope?.onControlUsed != null) {
        inner = Listener(
          behavior: HitTestBehavior.translucent,
          onPointerUp: (_) => scope!.onControlUsed!(role),
          child: inner,
        );
      }
      return SizedBox(height: slotCap, child: inner);
    }

    final List<Widget> titleControls = <Widget>[
      if (w.palette != null)
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: slotCap),
          child: FittedBox(fit: BoxFit.scaleDown, child: w.palette!),
        ),
      if (w.expanded != null)
        Flexible(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: slotCap),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: _ExpandCapsule(
                key: w.foldKey,
                expanded: isExpanded,
                onTap: w.onExpansionChanged == null
                    ? null
                    : () => w.onExpansionChanged!(!isExpanded),
              ),
            ),
          ),
        ),
    ];

    FlowControlRole roleOf(Widget widget, FlowControlRole fallback) =>
        widget is FlowRoleWidget
            ? (widget as FlowRoleWidget).flowRole
            : fallback;

    // 组装控件序列：头部行（收藏/拖拽紧贴主开关前）第一，
    // 其余按角色默认序，更多恒最后。
    final List<_FlowControl> controls = <_FlowControl>[];
    int seq = 0;
    final List<Widget> headParts = <Widget>[
      if (w.favoriteAction != null)
        capSlot(w.favoriteAction!, FlowControlRole.favorite),
      if (w.dragHandle != null) capSlot(w.dragHandle!, FlowControlRole.drag),
      if (w.mainSwitch != null) capSlot(w.mainSwitch!, FlowControlRole.main),
    ];
    if (headParts.isNotEmpty) {
      controls.add(_FlowControl(
        FlowControlRole.main,
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (int i = 0; i < headParts.length; i++) ...<Widget>[
              if (i > 0) const SizedBox(width: SkyCardTemplate.controlSpacing),
              headParts[i],
            ],
          ],
        ),
        seq++,
        isHead: true,
      ));
    }
    final List<_FlowControl> tail = <_FlowControl>[];
    void addTail(Widget? widget, FlowControlRole fallback) {
      if (widget == null) return;
      final FlowControlRole role = roleOf(widget, fallback);
      tail.add(_FlowControl(role, capSlot(widget, role), seq++));
    }

    addTail(w.statusControl, FlowControlRole.status);
    for (final Widget s in w.switches) {
      addTail(s, FlowControlRole.primary);
    }
    addTail(w.primaryAction, FlowControlRole.primary);
    for (final Widget e in w.extraActions) {
      addTail(e, FlowControlRole.extra);
    }
    addTail(w.removeAction, FlowControlRole.remove);

    int rank(FlowControlRole role) => role.index;
    int customRank(FlowControlRole role) {
      final int i = customOrder.indexOf(role);
      return i >= 0 ? i : customOrder.length + role.index;
    }

    int useCount(FlowControlRole role) {
      if (scope == null || _usageSnapshot == null) return 0;
      return _usageSnapshot![
              CardStyleConfig.flowUsageKey(scope.style.kind, role)] ??
          0;
    }

    // 按大小在渲染层量宽后排，这里保持默认序。
    if (sort != FlowControlSort.bySize) {
      tail.sort((_FlowControl a, _FlowControl b) {
        int c = 0;
        if (sort == FlowControlSort.byFrequency) {
          c = useCount(b.role).compareTo(useCount(a.role));
        } else if (sort == FlowControlSort.custom) {
          c = customRank(a.role).compareTo(customRank(b.role));
        }
        if (c == 0) c = rank(a.role).compareTo(rank(b.role));
        if (c == 0) c = a.index.compareTo(b.index);
        return c;
      });
    }
    controls.addAll(tail);
    if (w.moreAction != null) {
      controls.add(_FlowControl(
        FlowControlRole.more,
        capSlot(w.moreAction!, FlowControlRole.more),
        seq++,
        isMore: true,
      ));
    }

    final Widget? leftRest = w.attributeRow == null && summaryContent == null
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (w.attributeRow != null) ...<Widget>[
                const SizedBox(height: AppSpacing.s6),
                SizedBox(
                  key: const ValueKey<String>('sky-card-attribute-row'),
                  width: double.infinity,
                  child: w.attributeRow,
                ),
              ],
              if (summaryContent != null) ...<Widget>[
                SizedBox(
                    height:
                        w.attributeRow == null ? AppSpacing.s6 : AppSpacing.xs),
                SizedBox(width: double.infinity, child: summaryContent),
              ],
            ],
          );

    return _FlowCardLayout(
      gap: gap,
      titleMinWidth: SkyCardTemplate.titleMinWidth * textScale,
      sortBySize: sort == FlowControlSort.bySize,
      title: titleWithLeading,
      leftRest: leftRest,
      controls: titleControls.isEmpty
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (int i = 0; i < titleControls.length; i++) ...<Widget>[
                  if (i > 0) const SizedBox(width: SkyCardTemplate.railSpacing),
                  titleControls[i],
                ],
              ],
            ),
      flowControls: <Widget>[
        for (final _FlowControl c in controls)
          KeyedSubtree(
            key: ValueKey<String>('sky-flow-control-${c.role.name}-${c.index}'),
            child: c.widget,
          ),
      ],
      headCount: controls.isNotEmpty && controls.first.isHead ? 1 : 0,
      hasMore: controls.isNotEmpty && controls.last.isMore,
      expandedChild: w.child != null && isExpanded
          ? SizedBox(width: double.infinity, child: w.child)
          : null,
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
/// 与其正下方的流式开关。右列先排（宽度取调色板+展开行
/// 与开关最宽一排，封顶为卡宽减间距减标题最小宽，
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

/// 流式排布渲染：文字区定宽，开关先右列、余下整行。
class _FlowCardLayout extends MultiChildRenderObjectWidget {
  _FlowCardLayout({
    required this.gap,
    required this.titleMinWidth,
    required this.sortBySize,
    required Widget title,
    required Widget? leftRest,
    required Widget? controls,
    required List<Widget> flowControls,
    required this.headCount,
    required this.hasMore,
    required Widget? expandedChild,
  })  : hasLeftRest = leftRest != null,
        hasControls = controls != null,
        flowCount = flowControls.length,
        hasExpandedChild = expandedChild != null,
        super(children: <Widget>[
          title,
          leftRest ?? const SizedBox.shrink(),
          controls ?? const SizedBox.shrink(),
          expandedChild ?? const SizedBox.shrink(),
          ...flowControls,
        ]);

  final double gap;
  final double titleMinWidth;
  final bool sortBySize;
  final bool hasLeftRest;
  final bool hasControls;
  final int flowCount;
  final int headCount;
  final bool hasMore;
  final bool hasExpandedChild;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFlowCardLayout(
        gap: gap,
        titleMinWidth: titleMinWidth,
        sortBySize: sortBySize,
        hasLeftRest: hasLeftRest,
        hasControls: hasControls,
        flowCount: flowCount,
        headCount: headCount,
        hasMore: hasMore,
        hasExpandedChild: hasExpandedChild,
      );

  @override
  void updateRenderObject(
      BuildContext context, _RenderFlowCardLayout renderObject) {
    renderObject.gap = gap;
    renderObject.titleMinWidth = titleMinWidth;
    renderObject.sortBySize = sortBySize;
    renderObject.hasLeftRest = hasLeftRest;
    renderObject.hasControls = hasControls;
    renderObject.flowCount = flowCount;
    renderObject.headCount = headCount;
    renderObject.hasMore = hasMore;
    renderObject.hasExpandedChild = hasExpandedChild;
  }
}

class _FlowParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderFlowCardLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _FlowParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _FlowParentData> {
  _RenderFlowCardLayout({
    required double gap,
    required double titleMinWidth,
    required bool sortBySize,
    required bool hasLeftRest,
    required bool hasControls,
    required int flowCount,
    required int headCount,
    required bool hasMore,
    required bool hasExpandedChild,
  })  : _gap = gap,
        _titleMinWidth = titleMinWidth,
        _sortBySize = sortBySize,
        _hasLeftRest = hasLeftRest,
        _hasControls = hasControls,
        _flowCount = flowCount,
        _headCount = headCount,
        _hasMore = hasMore,
        _hasExpandedChild = hasExpandedChild;

  double _gap;
  double get gap => _gap;
  set gap(double v) {
    if (_gap == v) return;
    _gap = v;
    markNeedsLayout();
  }

  double _titleMinWidth;
  double get titleMinWidth => _titleMinWidth;
  set titleMinWidth(double v) {
    if (_titleMinWidth == v) return;
    _titleMinWidth = v;
    markNeedsLayout();
  }

  bool _sortBySize;
  bool get sortBySize => _sortBySize;
  set sortBySize(bool v) {
    if (_sortBySize == v) return;
    _sortBySize = v;
    markNeedsLayout();
  }

  bool _hasLeftRest;
  bool get hasLeftRest => _hasLeftRest;
  set hasLeftRest(bool v) {
    if (_hasLeftRest == v) return;
    _hasLeftRest = v;
    markNeedsLayout();
  }

  bool _hasControls;
  bool get hasControls => _hasControls;
  set hasControls(bool v) {
    if (_hasControls == v) return;
    _hasControls = v;
    markNeedsLayout();
  }

  int _flowCount;
  int get flowCount => _flowCount;
  set flowCount(int v) {
    if (_flowCount == v) return;
    _flowCount = v;
    markNeedsLayout();
  }

  int _headCount;
  int get headCount => _headCount;
  set headCount(int v) {
    if (_headCount == v) return;
    _headCount = v;
    markNeedsLayout();
  }

  bool _hasMore;
  bool get hasMore => _hasMore;
  set hasMore(bool v) {
    if (_hasMore == v) return;
    _hasMore = v;
    markNeedsLayout();
  }

  bool _hasExpandedChild;
  bool get hasExpandedChild => _hasExpandedChild;
  set hasExpandedChild(bool v) {
    if (_hasExpandedChild == v) return;
    _hasExpandedChild = v;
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
    final RenderBox leftRest = children[1];
    final RenderBox anchors = children[2];
    final RenderBox expandedChild = children[3];
    final List<RenderBox> flow = children.sublist(4);
    final double maxWidth = constraints.maxWidth;
    final bool finite = maxWidth.isFinite;

    final double reserve = finite
        ? (_titleMinWidth < maxWidth * 0.6 ? _titleMinWidth : maxWidth * 0.6)
        : _titleMinWidth;
    final double rightCap = finite
        ? (maxWidth - _gap - reserve).clamp(0, maxWidth)
        : double.infinity;
    final Size anchorsSize =
        layoutChild(anchors, BoxConstraints(maxWidth: rightCap));
    final List<Size> flowSizes = <Size>[
      for (final RenderBox c in flow)
        layoutChild(
            c, BoxConstraints(maxWidth: finite ? maxWidth : double.infinity)),
    ];
    // 右列宽：锚点与开关最宽者，封顶卡宽 45%（头部行除外，
    // 头部超宽时等比收缩由控件自身 FittedBox 处理不溢出）。
    double widest = anchorsSize.width;
    for (final Size s in flowSizes) {
      if (s.width > widest) widest = s.width;
    }
    final double colCap = finite ? maxWidth * 0.45 : widest;
    double rightWidth = widest > colCap ? colCap : widest;
    if (anchorsSize.width > rightWidth) rightWidth = anchorsSize.width;
    if (finite && rightWidth > rightCap && anchorsSize.width <= rightCap) {
      // 标题保底优先：右列不超过标题最小宽之外的空间，
      // 超宽开关进整行排，不挤标题成竖排。
      rightWidth = rightCap > anchorsSize.width ? rightCap : anchorsSize.width;
    }
    final bool hasRight = _hasControls || flow.isNotEmpty;
    final double leftWidth = !finite
        ? double.infinity
        : hasRight
            ? (maxWidth - _gap - rightWidth).clamp(0, maxWidth)
            : maxWidth;
    final Size titleSize =
        layoutChild(title, BoxConstraints(maxWidth: leftWidth));
    final Size leftRestSize =
        layoutChild(leftRest, BoxConstraints(maxWidth: leftWidth));
    final double titleAreaHeight = titleSize.height > anchorsSize.height
        ? titleSize.height
        : anchorsSize.height;
    final double textBottom = titleAreaHeight + leftRestSize.height;
    final double width = finite
        ? maxWidth
        : (titleSize.width > leftRestSize.width
                ? titleSize.width
                : leftRestSize.width) +
            (hasRight ? _gap + rightWidth : 0);

    // 排序（按大小：头部与更多锁死，中间按宽降序）。
    final List<int> order = List<int>.generate(flow.length, (int i) => i);
    if (_sortBySize && flow.length > _headCount + (_hasMore ? 1 : 0)) {
      final int start = _headCount;
      final int end = flow.length - (_hasMore ? 1 : 0);
      final List<int> middle = order.sublist(start, end)
        ..sort((int a, int b) {
          final int c = flowSizes[b].width.compareTo(flowSizes[a].width);
          return c != 0 ? c : a.compareTo(b);
        });
      order.replaceRange(start, end, middle);
    }

    final List<Offset> flowOffsets =
        List<Offset>.filled(flow.length, Offset.zero);
    double y =
        _hasControls ? anchorsSize.height + SkyCardTemplate.layerRowGap : 0;
    double columnBottom = y;
    final List<int> rowPhase = <int>[];
    bool rowStarted = false;
    for (int pos = 0; pos < order.length; pos++) {
      final int i = order[pos];
      final Size s = flowSizes[i];
      final bool isHead = pos < _headCount;
      final bool tooWide = !isHead && finite && s.width > rightWidth + 0.5;
      // 顺序不能倒置：一个开关进整行后，后面的开关不许
      // 再跳回右列排到它上面（编辑超宽进整行时测速不能
      // 反而排在编辑上方）。
      final bool fitsColumn = isHead ||
          (!rowStarted && !tooWide && y + s.height <= textBottom + 0.5);
      if (!fitsColumn) rowStarted = true;
      if (fitsColumn) {
        flowOffsets[i] = Offset(width - s.width, y);
        y += s.height + SkyCardTemplate.layerRowGap;
        columnBottom = y - SkyCardTemplate.layerRowGap;
      } else {
        rowPhase.add(i);
      }
    }
    double flowBottom = columnBottom;
    if (rowPhase.isNotEmpty) {
      double rowY = (textBottom > columnBottom ? textBottom : columnBottom) +
          SkyCardTemplate.layerRowGap;
      // 整行靠右：按序装行，行内左到右、整行右对齐，
      // 更多排最后自然落最右下。
      int start = 0;
      while (start < rowPhase.length) {
        double rowWidth = 0;
        double rowHeight = 0;
        int end = start;
        while (end < rowPhase.length) {
          final Size s = flowSizes[rowPhase[end]];
          final double add =
              (end == start ? 0 : SkyCardTemplate.controlSpacing) + s.width;
          if (end > start && finite && rowWidth + add > width) break;
          rowWidth += add;
          if (s.height > rowHeight) rowHeight = s.height;
          end++;
        }
        double x = width - rowWidth;
        for (int k = start; k < end; k++) {
          final int i = rowPhase[k];
          flowOffsets[i] = Offset(x, rowY);
          x += flowSizes[i].width + SkyCardTemplate.controlSpacing;
        }
        rowY += rowHeight + SkyCardTemplate.layerRowGap;
        start = end;
      }
      flowBottom = rowY - SkyCardTemplate.layerRowGap;
    }

    final double upperBottom =
        textBottom > flowBottom ? textBottom : flowBottom;
    Offset expandedOffset = Offset.zero;
    double height = upperBottom;
    if (_hasExpandedChild) {
      final Size expandedSize =
          layoutChild(expandedChild, BoxConstraints(maxWidth: width));
      final double top = upperBottom + SkyCardTemplate.layerRowGap;
      expandedOffset = Offset(0, top);
      height = top + expandedSize.height;
    } else {
      layoutChild(expandedChild, const BoxConstraints());
    }

    final Offset titleOffset = Offset(
      0,
      titleSize.height < anchorsSize.height
          ? (anchorsSize.height - titleSize.height) / 2
          : 0,
    );
    return (
      size: constraints.constrain(Size(width, height)),
      offsets: <Offset>[
        titleOffset,
        Offset(0, titleAreaHeight),
        Offset(width - anchorsSize.width, 0),
        expandedOffset,
        ...flowOffsets,
      ],
    );
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => _layout(
      constraints, (RenderBox c, BoxConstraints cc) => c.getDryLayout(cc)).size;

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
