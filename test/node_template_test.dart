// Unified node template: browse (全部节点） vs edit （进池）
// share one template plus conditions.
// - Browse: no pool header, no checkboxes, conditions only
//   filter display, current exit carries a text label,
//   测速/改测速链接 callbacks, floating locate/scroll capsule.
// - Edit: header/footer injected, checkboxes, last action
//   decides dynamic (conditions saved, future nodes auto-join)
//   vs manual (checked set only); the 自动加入新节点 switch
//   gates dynamic saving and manual toggling turns it off.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/core/models.dart' show kDirectMemberId, kRejectMemberId;
import 'package:skylane/data/app_controller.dart' show FavoriteScope;
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/widgets/node_template.dart';

ExitNode _node(
  String id,
  String name,
  String region, {
  int ms = 50,
  int score = 80,
  String protocol = 'VLESS',
  String source = '订阅A',
}) =>
    ExitNode(
      id: id,
      name: name,
      regionCode: region,
      regionName: region == 'JP' ? '日本' : '中国香港',
      city: '',
      protocol: protocol,
      latencyMs: ms,
      jitterMs: 0,
      lossPercent: 0,
      score: score,
      loadPercent: 0,
      uptimePercent: 0,
      downloadMbps: 0,
      uploadMbps: 0,
      exitIp: '',
      sourceName: source,
      latencyLabel: ms <= 0 ? '未测速' : '$ms ms',
    );

List<ExitNode> _nodes() => <ExitNode>[
      _node('jp1', '日本 01', 'JP', ms: 60),
      _node('jp2', '日本 02', 'JP', ms: 70),
      _node('hk1', '香港 01', 'HK', ms: 40),
      _node('hk2', '香港 02 3倍', 'HK', ms: 30, protocol: 'Trojan'),
    ];

Widget _host(Widget child, {double height = 900}) => MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: SizedBox(height: height, child: child),
      ),
    );

Future<void> _expandFilters(WidgetTester tester) async {
  await tester.tap(
    find.byKey(const ValueKey<String>('node-template-filter-toggle')),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _collapseFilters(WidgetTester tester) async {
  await tester.tap(
    find.byKey(const ValueKey<String>('node-template-filter-toggle')),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  testWidgets('browse: no checkbox/header, current text label, probe entries',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    String? tapped;
    bool probed = false;
    bool editedProbeUrl = false;
    await tester.pumpWidget(
      _host(
        NodeTemplate(
          nodes: _nodes(),
          currentNodeId: 'hk1',
          currentLabel: '兜底池当前',
          onNodeTap: (ExitNode n) => tapped = n.id,
          onProbe: () async {
            probed = true;
            return null;
          },
          onEditProbeUrl: () => editedProbeUrl = true,
          favoriteScopeOf: (ExitNode n) =>
              n.id == 'jp2' ? FavoriteScope.global : FavoriteScope.none,
          onFavoriteTap: (_) {},
        ),
        height: 1400,
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // No pool attributes, no checkboxes in browse.
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('自动加入新节点'), findsNothing);
    // Current exit stated once, in words; no check badge dot.
    expect(find.text('兜底池当前'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('node-current-label-hk1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('node-selected-check-hk1')),
      findsNothing,
    );
    // Favorite pins to the top of its group （日本组内 jp2 先于 jp1).
    expect(
      tester.getTopLeft(find.text('日本 02')).dy,
      lessThan(tester.getTopLeft(find.text('日本 01')).dy),
    );
    // Short list: floating capsule hidden.
    expect(
      find.byKey(const ValueKey<String>('node-template-capsule')),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey<String>('node-template-probe')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(probed, isTrue);
    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-probe-url')),
    );
    expect(editedProbeUrl, isTrue);

    await tester.tap(find.text('日本 01'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tapped, 'jp1');
    expect(tester.takeException(), isNull);
  });

  testWidgets('browse: condition filters display, collapsed tag × removes it',
      (WidgetTester tester) async {
    NodeFilterConditions? reported;
    await tester.pumpWidget(
      _host(
        NodeTemplate(
          nodes: _nodes(),
          currentNodeId: 'hk1',
          onConditionsChanged: (NodeFilterConditions c) => reported = c,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('香港 01'), findsOneWidget);

    await _expandFilters(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-chip-region-JP')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    // Browse: only display is filtered.
    expect(find.text('日本 01'), findsOneWidget);
    expect(find.text('香港 01'), findsNothing);
    expect(reported?.regions, <String>{'JP'});

    await _collapseFilters(tester);
    // Collapsed: active condition tag with always-visible ×.
    expect(find.text('地区·日本 JP'), findsOneWidget);
    final Finder removeTag =
        find.byKey(const ValueKey<String>('node-template-tag-region-JP'));
    expect(removeTag, findsOneWidget);
    await tester.tap(removeTag);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('地区·日本 JP'), findsNothing);
    expect(find.text('香港 01'), findsOneWidget);
    expect(reported?.isEmpty, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'edit dynamic: tap 日本 only checks Japan, conditions saved for auto-join',
      (WidgetTester tester) async {
    NodeMembership? membership;
    await tester.pumpWidget(
      _host(
        NodeTemplate(
          nodes: _nodes(),
          mode: NodeTemplateMode.edit,
          currentNodeId: 'hk1',
          currentLabel: '该池当前',
          header: const Text('池属性：日本池 · 自动'),
          footer: const Text('保存条'),
          initialCheckedIds: const <String>{'hk1'},
          initialAutoJoin: true,
          onMembershipChanged: (NodeMembership m) => membership = m,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // Header/footer injected, checkboxes present, current label once.
    expect(find.text('池属性：日本池 · 自动'), findsOneWidget);
    expect(find.text('保存条'), findsOneWidget);
    expect(find.byType(Checkbox), findsWidgets);
    expect(find.text('该池当前'), findsOneWidget);

    await _expandFilters(tester);
    // Switch visible in edit filter area, on.
    final Switch autoJoin = tester.widget<Switch>(
      find.byKey(const ValueKey<String>('node-template-auto-join')),
    );
    expect(autoJoin.value, isTrue);

    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-chip-region-JP')),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // Only Japan checked; Hong Kong rows still listed unchecked.
    expect(membership?.mode, NodeMembershipMode.dynamic);
    expect(membership?.checkedIds, <String>{'jp1', 'jp2'});
    expect(membership?.conditions.regions, <String>{'JP'});
    expect(membership?.autoJoin, isTrue);
    expect(find.textContaining('动态模式'), findsOneWidget);

    await _collapseFilters(tester);
    // Hong Kong rows stay listed, unchecked, in edit.
    expect(find.text('香港 01'), findsOneWidget);
    expect(
      tester
          .widget<Checkbox>(
            find.byKey(const ValueKey<String>('node-template-check-hk1')),
          )
          .value,
      isFalse,
    );
    expect(find.text('地区·日本 JP'), findsOneWidget);

    // Manual toggle: switches to manual, clears conditions,
    // auto-join switch turns off and says so.
    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-check-hk1')),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(membership?.mode, NodeMembershipMode.manual);
    expect(membership?.checkedIds, <String>{'jp1', 'jp2', 'hk1'});
    expect(membership?.conditions.isEmpty, isTrue);
    expect(membership?.autoJoin, isFalse);
    expect(find.text('地区·日本 JP'), findsNothing);
    expect(find.textContaining('现在按勾选保存'), findsOneWidget);
    expect(find.textContaining('自动加入新节点已关闭'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'edit switch off: condition checks current hits only, no dynamic saved',
      (WidgetTester tester) async {
    NodeMembership? membership;
    await tester.pumpWidget(
      _host(
        NodeTemplate(
          nodes: _nodes(),
          mode: NodeTemplateMode.edit,
          // Manual pool opens with the switch off by default.
          onMembershipChanged: (NodeMembership m) => membership = m,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await _expandFilters(tester);
    expect(
      tester
          .widget<Switch>(
            find.byKey(const ValueKey<String>('node-template-auto-join')),
          )
          .value,
      isFalse,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-chip-region-JP')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(membership?.mode, NodeMembershipMode.manual);
    expect(membership?.checkedIds, <String>{'jp1', 'jp2'});
    expect(membership?.conditions.isEmpty, isTrue);
    expect(membership?.autoJoin, isFalse);

    // Removing the last condition via × keeps the checked
    // set as a manual set instead of checking everything.
    await _collapseFilters(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-tag-region-JP')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(membership?.mode, NodeMembershipMode.manual);
    expect(membership?.checkedIds, <String>{'jp1', 'jp2'});
    expect(tester.takeException(), isNull);
  });

  testWidgets('edit: existing dynamic pool opens switch on, bulk + group check',
      (WidgetTester tester) async {
    NodeMembership? membership;
    await tester.pumpWidget(
      _host(
        NodeTemplate(
          nodes: _nodes(),
          mode: NodeTemplateMode.edit,
          initialConditions:
              const NodeFilterConditions(regions: <String>{'JP'}),
          initialCheckedIds: const <String>{'jp1', 'jp2'},
          onMembershipChanged: (NodeMembership m) => membership = m,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('动态模式'), findsOneWidget);
    await _expandFilters(tester);
    expect(
      tester
          .widget<Switch>(
            find.byKey(const ValueKey<String>('node-template-auto-join')),
          )
          .value,
      isTrue,
    );
    await _collapseFilters(tester);

    // Bulk all = manual action over the current list.
    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-bulk-all')),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(membership?.mode, NodeMembershipMode.manual);
    expect(
      membership?.checkedIds,
      <String>{'jp1', 'jp2', 'hk1', 'hk2'},
    );
    expect(membership?.autoJoin, isFalse);

    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-bulk-invert')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(membership?.checkedIds, isEmpty);

    // Group checkbox checks that group only.
    await tester.tap(
      find.byKey(
        const ValueKey<String>('node-template-group-check-日本 JP'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(membership?.checkedIds, <String>{'jp1', 'jp2'});

    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-bulk-clear')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(membership?.checkedIds, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('edit: 直连/拦截入池 sentinels join the checked set',
      (WidgetTester tester) async {
    NodeMembership? membership;
    await tester.pumpWidget(
      _host(
        NodeTemplate(
          nodes: _nodes(),
          mode: NodeTemplateMode.edit,
          initialAutoJoin: true,
          onMembershipChanged: (NodeMembership m) => membership = m,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await _expandFilters(tester);
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('node-template-chip-direct')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-chip-direct')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(membership?.mode, NodeMembershipMode.dynamic);
    expect(membership?.conditions.includeDirect, isTrue);
    expect(membership?.checkedIds, contains(kDirectMemberId));
    expect(membership?.checkedIds, isNot(contains(kRejectMemberId)));
    await _collapseFilters(tester);
    expect(find.text('直连 DIRECT'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'floating capsule: long list ↓ to bottom becomes ↑, locate clears filter',
      (WidgetTester tester) async {
    final List<ExitNode> many = <ExitNode>[
      for (int i = 0; i < 30; i++)
        _node('jp$i', '日本 ${i.toString().padLeft(2, '0')}', 'JP', ms: 50 + i),
      _node('hk1', '香港 01', 'HK', ms: 40),
    ];
    await tester.pumpWidget(
      _host(
        NodeTemplate(nodes: many, currentNodeId: 'hk1'),
        height: 700,
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const ValueKey<String>('node-template-capsule')),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.my_location_outlined), findsOneWidget);
    expect(find.byIcon(Icons.arrow_downward), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-scroll-end')),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.arrow_upward), findsOneWidget);
    expect(find.byIcon(Icons.arrow_downward), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-scroll-end')),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.arrow_downward), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('single: designated label, tap re-designates, filter tag ×',
      (WidgetTester tester) async {
    String? picked;
    await tester.pumpWidget(
      _host(
        NodeTemplate(
          nodes: _nodes(),
          mode: NodeTemplateMode.single,
          currentNodeId: 'jp1',
          header: const Text('当前指定横幅'),
          onNodeTap: (ExitNode n) => picked = n.id,
        ),
        height: 1400,
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('当前指定横幅'), findsOneWidget);
    expect(find.text('当前选中'), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);

    await _expandFilters(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-chip-region-HK')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('日本 01'), findsNothing);
    await _collapseFilters(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('node-template-tag-region-HK')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('日本 01'), findsOneWidget);

    await tester.tap(find.text('香港 01'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(picked, 'hk1');
    expect(tester.takeException(), isNull);
  });

  testWidgets('ordered: hop chips, toggle callback, no checkbox',
      (WidgetTester tester) async {
    final List<String> order = <String>['jp1'];
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            return NodeTemplate(
              nodes: _nodes(),
              mode: NodeTemplateMode.ordered,
              selectedOrder: List<String>.of(order),
              currentLabel: '首跳',
              onToggleOrdered: (String id) => setState(() {
                order.contains(id) ? order.remove(id) : order.add(id);
              }),
            );
          },
        ),
        height: 1400,
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('第 1 跳'), findsOneWidget);
    expect(find.text('首跳'), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);

    await tester.tap(find.text('香港 01'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(order, <String>['jp1', 'hk1']);
    expect(find.text('第 2 跳'), findsOneWidget);

    await tester.tap(find.text('日本 01'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(order, <String>['hk1']);
    expect(find.text('第 1 跳'), findsOneWidget);
    expect(find.text('第 2 跳'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('nodeMatchesConditions: scope/region/name/multiplier intersect', () {
    final ExitNode jp = _node('jp1', '日本 01', 'JP', ms: 60);
    final ExitNode hkFast = _node('hk2', '香港 02 3倍', 'HK', ms: 30);
    const NodeFilterConditions byRegion =
        NodeFilterConditions(regions: <String>{'JP'});
    expect(nodeMatchesConditions(jp, byRegion), isTrue);
    expect(nodeMatchesConditions(hkFast, byRegion), isFalse);

    const NodeFilterConditions capped =
        NodeFilterConditions(excludeMultiplierAbove: 2);
    expect(nodeMatchesConditions(jp, capped), isTrue);
    expect(nodeMatchesConditions(hkFast, capped), isFalse);

    const NodeFilterConditions named = NodeFilterConditions(
      nameInclude: <String>['日本'],
      nameExclude: <String>['02'],
    );
    expect(nodeMatchesConditions(jp, named), isTrue);
    expect(nodeMatchesConditions(hkFast, named), isFalse);

    const NodeFilterConditions favorites =
        NodeFilterConditions(scope: NodeDisplayScope.favorite);
    expect(nodeMatchesConditions(jp, favorites, isFavorite: true), isTrue);
    expect(nodeMatchesConditions(jp, favorites), isFalse);

    const NodeFilterConditions ungrouped =
        NodeFilterConditions(scope: NodeDisplayScope.ungrouped);
    expect(nodeMatchesConditions(jp, ungrouped, isUngrouped: true), isTrue);
    expect(nodeMatchesConditions(jp, ungrouped), isFalse);
  });
}
