// 流式卡新口径（experiment/flow-card）：文字优先、开关适应。
// 短文字余下开关整行靠右，长文字开关在右侧列排；默认序
// 编辑在测速前、更多恒最右下；排序默认/大小/频率（快照，
// 重开生效）/自定义，头部收藏拖拽与更多锁死；说明流式
// 排满 vs 一行一项；属性徽标角色→处置→归属→模式→其他；
// 旧 JSON（信息样式四档/左右间距/自适应固定高度）迁移
// 且保存不写回退役键。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/ui/widgets/card_system.dart';
import 'package:skylane/ui/widgets/pool_card.dart';

Widget _box(String key, double width, [double height = 20]) => Container(
      key: ValueKey<String>(key),
      width: width,
      height: height,
      color: Colors.blueGrey,
    );

Widget _ctl(FlowControlRole role, double width) => FlowControlMark(
      role: role,
      child: _box('ctl-${role.name}', width),
    );

ResolvedCardStyle _style({
  FlowControlSort sort = FlowControlSort.defaultOrder,
  FlowTextLayout layout = FlowTextLayout.flow,
  List<FlowControlRole>? order,
}) =>
    CardStyleConfig(
      global: CardStylePatch(
        custom: CardCustomStyle(
          flowSort: sort,
          flowTextLayout: layout,
          flowOrder: order,
        ),
      ),
    ).resolve();

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  ResolvedCardStyle? style,
  Map<String, int> usage = const <String, int>{},
  double width = 400,
}) async {
  tester.view.physicalSize = const Size(900, 3600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            child: FlowCardScope(
              style: style ?? _style(),
              usageCounts: usage,
              onControlUsed: null,
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
}

Offset _pos(WidgetTester tester, String key) =>
    tester.getTopLeft(find.byKey(ValueKey<String>(key)));
double _right(WidgetTester tester, String key) =>
    tester.getTopRight(find.byKey(ValueKey<String>(key))).dx;

/// 按阅读顺序（先行后列）排角色名，守开关顺序。
List<String> _readingOrder(WidgetTester tester, List<FlowControlRole> roles) {
  final List<FlowControlRole> sorted = List<FlowControlRole>.of(roles)
    ..sort((FlowControlRole a, FlowControlRole b) {
      final Offset pa = _pos(tester, 'ctl-${a.name}');
      final Offset pb = _pos(tester, 'ctl-${b.name}');
      final int row = (pa.dy / 10).round().compareTo((pb.dy / 10).round());
      return row != 0 ? row : pa.dx.compareTo(pb.dx);
    });
  return <String>[for (final FlowControlRole r in sorted) r.name];
}

void _expectNoBarOrLayer() {
  expect(
      find.byKey(const ValueKey<String>('sky-card-action-bar')), findsNothing,
      reason: '流式卡没有底部操作条');
  expect(
      find.byKey(const ValueKey<String>('sky-card-switch-layer')), findsNothing,
      reason: '流式卡没有开关层容器');
}

void main() {
  testWidgets('短文字：余下开关整行靠右，编辑在测速前，更多最右下', (WidgetTester tester) async {
    await _pump(
      tester,
      SkyCardTemplate(
        title: '香港池',
        summary: <Widget>[_box('sum-a', 60, 18)],
        expanded: false,
        onExpansionChanged: (_) {},
        mainSwitch: _ctl(FlowControlRole.main, 40),
        // 故意乱序传入：测速作主操作、编辑在附加里。
        primaryAction: _ctl(FlowControlRole.speed, 60),
        extraActions: <Widget>[_ctl(FlowControlRole.edit, 60)],
        moreAction: _ctl(FlowControlRole.more, 40),
      ),
    );
    _expectNoBarOrLayer();
    // 短文字排完，编辑/测速/更多整行靠右同行。
    expect(_pos(tester, 'ctl-edit').dy, _pos(tester, 'ctl-speed').dy);
    expect(_pos(tester, 'ctl-speed').dy, _pos(tester, 'ctl-more').dy);
    expect(_pos(tester, 'ctl-edit').dx, lessThan(_pos(tester, 'ctl-speed').dx),
        reason: '默认序编辑在测速前');
    expect(_pos(tester, 'ctl-speed').dx, lessThan(_pos(tester, 'ctl-more').dx));
    expect(_right(tester, 'ctl-more'), closeTo(400, 0.5),
        reason: '更多最右下、整行右对齐');
    expect(
        _pos(tester, 'ctl-more').dy, greaterThan(_pos(tester, 'ctl-main').dy));
  });

  testWidgets('长文字：开关在右侧列排，文字与开关间距一个汉字', (WidgetTester tester) async {
    await _pump(
      tester,
      SkyCardTemplate(
        title: '香港池',
        summaryWidget: _box('text-block', 314, 240),
        expanded: false,
        onExpansionChanged: (_) {},
        mainSwitch: _ctl(FlowControlRole.main, 72),
        primaryAction: _ctl(FlowControlRole.speed, 72),
        extraActions: <Widget>[
          _ctl(FlowControlRole.edit, 72),
          _ctl(FlowControlRole.update, 72),
        ],
        moreAction: _ctl(FlowControlRole.more, 48),
      ),
    );
    _expectNoBarOrLayer();
    // 右列从上到下：主开关→编辑→测速→更新→更多，右缘齐。
    final List<String> order = _readingOrder(tester, <FlowControlRole>[
      FlowControlRole.main,
      FlowControlRole.edit,
      FlowControlRole.speed,
      FlowControlRole.update,
      FlowControlRole.more,
    ]);
    expect(order, <String>['main', 'edit', 'speed', 'update', 'more']);
    for (final String role in order) {
      expect(_right(tester, 'ctl-$role'), closeTo(400, 0.5), reason: role);
    }
    // 文字列右缘与开关列左缘恰一个汉字约 14。
    expect(_pos(tester, 'ctl-edit').dx - _right(tester, 'text-block'),
        closeTo(14, 0.5));
    // 更多在右列底部、仍在文字底部上方（不沉底）。
    expect(
        _pos(tester, 'ctl-more').dy,
        lessThan(tester
            .getBottomLeft(find.byKey(const ValueKey<String>('text-block')))
            .dy));
  });

  testWidgets('默认序：乱序传入仍按状态→编辑→测速→更新→换节点→常用→其他→移出→更多',
      (WidgetTester tester) async {
    await _pump(
      tester,
      SkyCardTemplate(
        title: '香港池',
        summary: <Widget>[_box('sum-a', 60, 18)],
        expanded: false,
        onExpansionChanged: (_) {},
        favoriteAction: _ctl(FlowControlRole.favorite, 24),
        dragHandle: _ctl(FlowControlRole.drag, 24),
        mainSwitch: _ctl(FlowControlRole.main, 40),
        switches: <Widget>[_ctl(FlowControlRole.status, 40)],
        primaryAction: _ctl(FlowControlRole.speed, 40),
        extraActions: <Widget>[
          _ctl(FlowControlRole.extra, 40),
          _ctl(FlowControlRole.update, 40),
          _ctl(FlowControlRole.edit, 40),
          _ctl(FlowControlRole.switchNode, 40),
          _ctl(FlowControlRole.primary, 40),
        ],
        removeAction: _ctl(FlowControlRole.remove, 40),
        moreAction: _ctl(FlowControlRole.more, 40),
      ),
    );
    // 头部行收藏→拖拽紧贴主开关前、同行。
    expect(_pos(tester, 'ctl-favorite').dy, _pos(tester, 'ctl-main').dy);
    expect(_pos(tester, 'ctl-drag').dy, _pos(tester, 'ctl-main').dy);
    expect(
        _pos(tester, 'ctl-favorite').dx, lessThan(_pos(tester, 'ctl-drag').dx));
    expect(_pos(tester, 'ctl-drag').dx, lessThan(_pos(tester, 'ctl-main').dx));
    expect(
      _readingOrder(tester, <FlowControlRole>[
        FlowControlRole.status,
        FlowControlRole.edit,
        FlowControlRole.speed,
        FlowControlRole.update,
        FlowControlRole.switchNode,
        FlowControlRole.primary,
        FlowControlRole.extra,
        FlowControlRole.remove,
        FlowControlRole.more,
      ]),
      <String>[
        'status',
        'edit',
        'speed',
        'update',
        'switchNode',
        'primary',
        'extra',
        'remove',
        'more',
      ],
    );
    expect(_right(tester, 'ctl-more'), closeTo(400, 0.5));
  });

  testWidgets('更多恒最右下：溢出换行仍最后，头部锁死', (WidgetTester tester) async {
    await _pump(
      tester,
      SkyCardTemplate(
        title: '香港池',
        summary: <Widget>[_box('sum-a', 60, 18)],
        expanded: false,
        onExpansionChanged: (_) {},
        mainSwitch: _ctl(FlowControlRole.main, 40),
        extraActions: <Widget>[
          for (int i = 0; i < 6; i++)
            FlowControlMark(
              role: FlowControlRole.extra,
              child: _box('extra-$i', 90),
            ),
        ],
        moreAction: _ctl(FlowControlRole.more, 40),
      ),
    );
    // 溢出整行换行不进更多菜单：六个其他全在，更多在
    // 最下方一行最右、右缘对齐卡右缘。
    for (int i = 0; i < 6; i++) {
      expect(find.byKey(ValueKey<String>('extra-$i')), findsOneWidget);
      expect(_pos(tester, 'ctl-more').dy,
          greaterThanOrEqualTo(_pos(tester, 'extra-$i').dy),
          reason: '更多不高于 extra-$i');
    }
    expect(_right(tester, 'ctl-more'), closeTo(400, 0.5));
    expect(
        _pos(tester, 'ctl-more').dy, greaterThan(_pos(tester, 'ctl-main').dy));
  });

  testWidgets('按大小排序：宽者先，头部与更多锁死', (WidgetTester tester) async {
    await _pump(
      tester,
      SkyCardTemplate(
        title: '香港池',
        summary: <Widget>[_box('sum-a', 60, 18)],
        expanded: false,
        onExpansionChanged: (_) {},
        mainSwitch: _ctl(FlowControlRole.main, 40),
        primaryAction: _ctl(FlowControlRole.speed, 100),
        extraActions: <Widget>[
          _ctl(FlowControlRole.edit, 40),
          _ctl(FlowControlRole.update, 60),
        ],
        removeAction: _ctl(FlowControlRole.remove, 40),
        moreAction: _ctl(FlowControlRole.more, 40),
      ),
      style: _style(sort: FlowControlSort.bySize),
    );
    expect(
      _readingOrder(tester, <FlowControlRole>[
        FlowControlRole.edit,
        FlowControlRole.speed,
        FlowControlRole.update,
        FlowControlRole.remove,
        FlowControlRole.more,
      ]),
      <String>['speed', 'update', 'edit', 'remove', 'more'],
      reason: '宽 100→60→40（同宽按默认序编辑在移出前），更多锁死最后',
    );
    expect(_pos(tester, 'ctl-main').dy, lessThan(_pos(tester, 'ctl-speed').dy),
        reason: '主开关头部锁死不参与大小排序');
  });

  testWidgets('按频率排序：快照不即时重排，重开生效', (WidgetTester tester) async {
    Widget card({Key? key}) => SkyCardTemplate(
          key: key,
          title: '香港池',
          summary: <Widget>[_box('sum-a', 60, 18)],
          expanded: false,
          onExpansionChanged: (_) {},
          mainSwitch: _ctl(FlowControlRole.main, 40),
          primaryAction: _ctl(FlowControlRole.speed, 40),
          extraActions: <Widget>[
            _ctl(FlowControlRole.edit, 40),
            _ctl(FlowControlRole.update, 40),
          ],
          moreAction: _ctl(FlowControlRole.more, 40),
        );
    const List<FlowControlRole> tail = <FlowControlRole>[
      FlowControlRole.edit,
      FlowControlRole.speed,
      FlowControlRole.update,
      FlowControlRole.more,
    ];
    await _pump(
      tester,
      card(),
      style: _style(sort: FlowControlSort.byFrequency),
      usage: const <String, int>{
        'all.edit': 1,
        'all.speed': 9,
        'all.update': 5
      },
    );
    expect(_readingOrder(tester, tail),
        <String>['speed', 'update', 'edit', 'more'],
        reason: '按计数降序，更多锁死');
    // 同一页面内计数变了不即时重排（快照）。
    await _pump(
      tester,
      card(),
      style: _style(sort: FlowControlSort.byFrequency),
      usage: const <String, int>{
        'all.edit': 99,
        'all.speed': 9,
        'all.update': 5
      },
    );
    expect(_readingOrder(tester, tail),
        <String>['speed', 'update', 'edit', 'more'],
        reason: '点击只计数、当前页不跳位');
    // 重开页面（新 State）按新计数排。
    await _pump(
      tester,
      card(key: const ValueKey<String>('reopen')),
      style: _style(sort: FlowControlSort.byFrequency),
      usage: const <String, int>{
        'all.edit': 99,
        'all.speed': 9,
        'all.update': 5
      },
    );
    expect(_readingOrder(tester, tail),
        <String>['edit', 'speed', 'update', 'more'],
        reason: '重开后编辑升到最前');
  });

  test('频率计数模型：记录封顶、清除清空', () {
    CardStyleConfig config = const CardStyleConfig();
    config = config.recordFlowUse(CardKind.all, FlowControlRole.speed);
    config = config.recordFlowUse(CardKind.all, FlowControlRole.speed);
    expect(config.flowUseCount(CardKind.all, FlowControlRole.speed), 2);
    expect(config.clearFlowUsage().flowUsageCounts, isEmpty);
    expect(config.clearFlowUsage().global, config.global, reason: '清除频率不动样式');
  });

  testWidgets('自定义顺序：按用户序排，头部与更多锁死，缺项按默认补后', (WidgetTester tester) async {
    await _pump(
      tester,
      SkyCardTemplate(
        title: '香港池',
        summary: <Widget>[_box('sum-a', 60, 18)],
        expanded: false,
        onExpansionChanged: (_) {},
        favoriteAction: _ctl(FlowControlRole.favorite, 24),
        dragHandle: _ctl(FlowControlRole.drag, 24),
        mainSwitch: _ctl(FlowControlRole.main, 40),
        switches: <Widget>[_ctl(FlowControlRole.status, 40)],
        primaryAction: _ctl(FlowControlRole.speed, 40),
        extraActions: <Widget>[
          _ctl(FlowControlRole.edit, 40),
          _ctl(FlowControlRole.update, 40),
        ],
        removeAction: _ctl(FlowControlRole.remove, 40),
        moreAction: _ctl(FlowControlRole.more, 40),
      ),
      style: _style(
        sort: FlowControlSort.custom,
        order: const <FlowControlRole>[
          FlowControlRole.more,
          FlowControlRole.remove,
          FlowControlRole.update,
          FlowControlRole.speed,
          FlowControlRole.edit,
          FlowControlRole.main,
        ],
      ),
    );
    // 头部收藏→拖拽→主开关不被自定义序打乱。
    expect(
        _pos(tester, 'ctl-favorite').dx, lessThan(_pos(tester, 'ctl-drag').dx));
    expect(_pos(tester, 'ctl-drag').dx, lessThan(_pos(tester, 'ctl-main').dx));
    expect(
      _readingOrder(tester, <FlowControlRole>[
        FlowControlRole.status,
        FlowControlRole.edit,
        FlowControlRole.speed,
        FlowControlRole.update,
        FlowControlRole.remove,
        FlowControlRole.more,
      ]),
      <String>['remove', 'update', 'speed', 'edit', 'status', 'more'],
      reason: '自定义序生效，未列出的状态按默认补后、更多仍最后',
    );
  });

  testWidgets('说明排版：流式同行排满 vs 一行一项逐行', (WidgetTester tester) async {
    Widget card() => SkyCardTemplate(
          title: '香港池',
          summary: <Widget>[
            _box('sum-a', 60, 18),
            _box('sum-b', 60, 18),
            _box('sum-c', 60, 18),
          ],
          expanded: false,
          onExpansionChanged: (_) {},
          moreAction: _ctl(FlowControlRole.more, 40),
        );
    await _pump(tester, card(), style: _style(layout: FlowTextLayout.flow));
    expect(_pos(tester, 'sum-a').dy, _pos(tester, 'sum-b').dy,
        reason: '流式排满同行');
    expect(_pos(tester, 'sum-b').dy, _pos(tester, 'sum-c').dy);
    expect(_pos(tester, 'sum-a').dx, lessThan(_pos(tester, 'sum-b').dx));

    await _pump(tester, card(), style: _style(layout: FlowTextLayout.lines));
    expect(_pos(tester, 'sum-a').dy, lessThan(_pos(tester, 'sum-b').dy),
        reason: '一行一项逐行');
    expect(_pos(tester, 'sum-b').dy, lessThan(_pos(tester, 'sum-c').dy));
    expect(_pos(tester, 'sum-a').dx, _pos(tester, 'sum-b').dx,
        reason: '逐行左缘对齐');
    expect(_pos(tester, 'sum-b').dx, _pos(tester, 'sum-c').dx);
  });

  testWidgets('属性徽标顺序：角色→处置→归属→模式→其他，同类保原序', (WidgetTester tester) async {
    await _pump(
      tester,
      const AttributeBadgeRow(
        badges: <CardBadge>[
          CardBadge('其他甲', Colors.grey),
          CardBadge('自动', Colors.blue, kind: AttributeKind.mode),
          CardBadge('共用', Colors.teal, kind: AttributeKind.ownership),
          CardBadge('代理', Colors.green, kind: AttributeKind.disposition),
          CardBadge('兜底', Colors.orange, kind: AttributeKind.role),
          CardBadge('其他乙', Colors.grey),
        ],
      ),
    );
    final List<String> labels = <String>['兜底', '代理', '共用', '自动', '其他甲', '其他乙'];
    for (int i = 1; i < labels.length; i++) {
      expect(
        tester.getTopLeft(find.text(labels[i - 1])).dx,
        lessThan(tester.getTopLeft(find.text(labels[i])).dx),
        reason: '${labels[i - 1]} 在 ${labels[i]} 前',
      );
    }
  });

  test('旧 JSON 迁移：详细→一行一项，其余→流式，退役键不写回', () {
    for (final (String, FlowTextLayout) pair in <(String, FlowTextLayout)>[
      ('detailed', FlowTextLayout.lines),
      ('compact', FlowTextLayout.flow),
      ('badge', FlowTextLayout.flow),
      ('custom', FlowTextLayout.flow),
    ]) {
      final CardStyleConfig config = CardStyleConfig.fromJson(<String, dynamic>{
        'global': <String, dynamic>{
          'infoStyle': pair.$1,
          'fields': <String>['status'],
          'custom': <String, dynamic>{
            'railGap': 28,
            'adaptiveHeight': false,
            'fixedHeight': 140,
          },
        },
      });
      expect(config.resolve().flowTextLayout, pair.$2, reason: pair.$1);
      expect(config.resolve().railGap, 14, reason: '左右间距退役恒一个汉字');
      expect(config.resolve().visual(SkyPalette.light).adaptiveHeight, isTrue,
          reason: '自适应/固定高度退役恒随内容');
      final String saved = config.toJson().toString();
      for (final String retired in <String>[
        'infoStyle',
        'fields',
        'railGap',
        'adaptiveHeight',
        'fixedHeight',
      ]) {
        expect(saved, isNot(contains(retired)),
            reason: '${pair.$1} 保存不写回 $retired');
      }
    }
    // 新键优先于旧迁移。
    final CardStyleConfig both = CardStyleConfig.fromJson(<String, dynamic>{
      'global': <String, dynamic>{
        'infoStyle': 'detailed',
        'custom': <String, dynamic>{'flowTextLayout': 'flow'},
      },
    });
    expect(both.resolve().flowTextLayout, FlowTextLayout.flow);
  });

  test('流式字段 JSON 往返：排序/排版/自定义序/频率计数', () {
    const CardStyleConfig config = CardStyleConfig(
      global: CardStylePatch(
        custom: CardCustomStyle(
          flowSort: FlowControlSort.custom,
          flowTextLayout: FlowTextLayout.lines,
          flowOrder: <FlowControlRole>[
            FlowControlRole.main,
            FlowControlRole.speed,
            FlowControlRole.edit,
            FlowControlRole.more,
          ],
        ),
      ),
      flowUsageCounts: <String, int>{'all.speed': 3},
    );
    final CardStyleConfig back = CardStyleConfig.fromJson(config.toJson());
    expect(back.resolve().flowSort, FlowControlSort.custom);
    expect(back.resolve().flowTextLayout, FlowTextLayout.lines);
    expect(back.resolve().flowOrder, config.resolve().flowOrder);
    expect(back.flowUsageCounts, config.flowUsageCounts);
    // 未知枚举丢弃回默认，不崩。
    final CardStyleConfig junk = CardStyleConfig.fromJson(<String, dynamic>{
      'global': <String, dynamic>{
        'custom': <String, dynamic>{
          'flowSort': 'nope',
          'flowTextLayout': 'nope',
          'flowOrder': <String>['nope', 'edit'],
        },
      },
    });
    expect(junk.resolve().flowSort, FlowControlSort.defaultOrder);
    expect(junk.resolve().flowTextLayout, FlowTextLayout.flow);
  });
}
