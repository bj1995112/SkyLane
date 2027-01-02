// Widget tests for the unified exit-pool editor shared by
// 代理 → 分组 and 策略 → 出口池: pool attributes + 当前选中
// banner + 出口走向 in the sheet, membership in the unified
// NodeTemplate edit mode (one checked set, filter conditions
// that re-check only hits, the 「自动加入新节点」 switch
// deciding whether saving stores the conditions or the
// checked set, manual checks converting to a manual set,
// removable condition tags, 当前选中 stated in words).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/ui/widgets/common_widgets.dart';
import 'package:skylane/ui/widgets/pool_editor_sheet.dart';

const List<PoolEditorNode> _nodes = <PoolEditorNode>[
  PoolEditorNode(
    id: 'jp1',
    name: 'JP 01',
    regionCode: 'JP',
    protocolLabel: 'Shadowsocks',
    sourceName: '订阅A',
    sourceId: 'subA',
    protocolWire: 'shadowsocks',
  ),
  PoolEditorNode(
    id: 'jp2',
    name: 'JP 02',
    regionCode: 'JP',
    protocolLabel: 'VLESS',
    sourceName: '订阅A',
    sourceId: 'subA',
    protocolWire: 'vless',
  ),
  PoolEditorNode(
    id: 'hk1',
    name: 'HK 01',
    regionCode: 'HK',
    protocolLabel: 'Trojan',
    sourceName: '订阅B',
    sourceId: 'subB',
    protocolWire: 'trojan',
  ),
];

Future<PoolEditorResult? Function()> _openEditor(
  WidgetTester tester, {
  ExitPool? existing,
  List<PoolEditorNode> nodes = _nodes,
}) async {
  PoolEditorResult? result;
  tester.view.physicalSize = const Size(780, 1688);
  tester.view.devicePixelRatio = 2.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () async {
              result = await showPoolEditorSheet(
                context,
                nodes: nodes,
                existing: existing,
              );
            },
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
  return () => result;
}

Finder _key(String key) => find.byKey(ValueKey<String>(key));

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  // Clear any snackbar from a manual toggle so it cannot
  // cover the next tap target.
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
  for (int i = 0; i < 12 && finder.evaluate().isEmpty; i++) {
    // 从可见区域拖（滚动卡行变高后列表中心可能
    // 落在视口外，drag finder 会打空）。
    await tester.dragFrom(const Offset(195, 520), const Offset(0, -400));
    await tester.pumpAndSettle();
  }
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _expandFilter(WidgetTester tester) =>
    _tapVisible(tester, _key('node-template-filter-toggle'));

Future<void> _collapseFilter(WidgetTester tester) =>
    _tapVisible(tester, _key('node-template-filter-toggle'));

/// The 自动加入 switch lives in the expanded filter panel.
bool _autoJoinOn(WidgetTester tester) =>
    tester.widget<Switch>(_key('node-template-auto-join')).value;

Future<void> _tapNode(WidgetTester tester, String id) =>
    _tapVisible(tester, _key('node-template-check-$id'));

Future<void> _save(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
  await tester.tap(find.text('保存'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('create: pick nodes individually, choose 智能, save',
      (WidgetTester tester) async {
    final PoolEditorResult? Function() result = await _openEditor(tester);
    expect(find.text('新建出口池'), findsOneWidget);
    // All five modes are offered.
    for (final String mode in <String>['手动', '自动', '智能', '故障转移', '负载均衡']) {
      expect(find.text(mode), findsOneWidget, reason: mode);
    }
    await tester.enterText(_key('pool-editor-name'), '我的池');
    await _tapVisible(tester, find.text('智能'));
    // Individual picks across regions.
    await _tapNode(tester, 'jp1');
    await _tapNode(tester, 'hk1');
    expect(find.textContaining('已选 2/3'), findsOneWidget);
    // 出口走向： smart mode exits via the probed winner, the
    // current pick is only the manual fallback landing.
    expect(
      find.text('走向：本机 → 本池按测速选出的节点（手动落位 JP 01）→ 目标'),
      findsOneWidget,
    );
    await _save(tester);
    final ExitPool pool = result()!.pool!;
    expect(pool.name, '我的池');
    expect(pool.selectorType, SelectorType.smart);
    expect(pool.nodeIds.toSet(), <String>{'jp1', 'hk1'});
    expect(pool.includeAll, isFalse);
    expect(pool.regionFilter, isEmpty);
    expect(pool.excludedNodeIds, isEmpty);
  });

  testWidgets(
      'mode selector: shared one-row five segments, same order '
      'as expanded card, tap switches', (WidgetTester tester) async {
    await _openEditor(tester);
    expect(find.byType(PoolModeSegmentsControl), findsOneWidget);
    expect(find.byType(SegmentedCapsule), findsOneWidget);
    const List<String> order = <String>['自动', '智能', '手动', '故障转移', '负载均衡'];
    final List<Offset> centers = <Offset>[
      for (final String mode in order) tester.getCenter(find.text(mode)),
    ];
    // One row: same vertical centre; order left to right.
    for (int i = 1; i < centers.length; i++) {
      expect(centers[i].dy, closeTo(centers[0].dy, 0.5), reason: order[i]);
      expect(centers[i].dx, greaterThan(centers[i - 1].dx), reason: order[i]);
    }
    // Non-equal widths: four-character segments wider than
    // two-character ones.
    final double autoWidth = tester.getSize(find.text('自动')).width;
    final double failoverWidth = tester.getSize(find.text('故障转移')).width;
    expect(failoverWidth, greaterThan(autoWidth));
    await _tapVisible(tester, find.text('手动'));
    expect(
      find.text('手动固定，不定期测速；故障切换开启时，确认故障才换同池可用节点'),
      findsOneWidget,
    );
  });

  testWidgets(
      'mode selector falls back to 3+2 when labels cannot '
      'stay whole in one row', (WidgetTester tester) async {
    String selected = '自动';
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 200,
              child: PoolModeSegmentsControl(
                selected: selected,
                onSelected: (String v) => selected = v,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SegmentedCapsule), findsNWidgets(2));
    final double firstRowY = tester.getCenter(find.text('自动')).dy;
    expect(tester.getCenter(find.text('手动')).dy, closeTo(firstRowY, 0.5));
    expect(tester.getCenter(find.text('故障转移')).dy, greaterThan(firstRowY));
    await tester.tap(find.text('负载均衡'));
    expect(selected, '负载均衡');
  });

  testWidgets('bulk actions and search operate on the filtered list',
      (WidgetTester tester) async {
    final PoolEditorResult? Function() result = await _openEditor(tester);
    await tester.enterText(_key('pool-editor-name'), '批量池');
    await _tapVisible(tester, _key('node-template-search'));
    await tester.enterText(_key('node-template-search'), 'JP');
    await tester.pumpAndSettle();
    expect(find.text('HK 01'), findsNothing);
    await _tapVisible(tester, find.text('全选（当前列表）'));
    expect(find.textContaining('已选 2/3'), findsOneWidget);
    await _tapVisible(tester, find.text('反选'));
    expect(find.textContaining('已选 0/3'), findsOneWidget);
    await _tapVisible(tester, find.text('全选（当前列表）'));
    await tester.enterText(_key('node-template-search'), '');
    await tester.pumpAndSettle();
    // Grouping by subscription is available in the filter.
    await _expandFilter(tester);
    await _tapVisible(tester, _key('node-template-chip-group-subscription'));
    await _collapseFilter(tester);
    expect(find.text('订阅A'), findsOneWidget);
    // 订阅B 组头在折叠下方，滚到可见再断言。
    for (int i = 0; i < 12 && find.text('订阅B').evaluate().isEmpty; i++) {
      await tester.dragFrom(const Offset(195, 520), const Offset(0, -400));
      await tester.pumpAndSettle();
    }
    expect(find.text('订阅B'), findsOneWidget);
    await _save(tester);
    expect(result()!.pool!.nodeIds.toSet(), <String>{'jp1', 'jp2'});
  });

  testWidgets('specified pool: tapping 日本 checks only Japan, save keeps it',
      (WidgetTester tester) async {
    // Existing manual （指定） pool holding only HK: the old
    // dynamic∪指定 semantics made tapping 日本 a no-op.
    final ExitPool existing = ExitPool(
      id: 'pool-specified',
      name: '指定池',
      nodeIds: <String>['hk1'],
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    expect(find.textContaining('已选 1/3'), findsOneWidget);
    await _expandFilter(tester);
    expect(_autoJoinOn(tester), isFalse, reason: '手动池默认关');
    await _tapVisible(tester, _key('node-template-chip-region-JP'));
    // Only the hits stay checked; the old HK pick is gone.
    expect(find.textContaining('已选 2/3'), findsOneWidget);
    expect(find.textContaining('手动落位：JP 01'), findsOneWidget);
    await _save(tester);
    final ExitPool pool = result()!.pool!;
    expect(pool.nodeIds.toSet(), <String>{'jp1', 'jp2'});
    // Switch off: dynamic fields are cleared on save.
    expect(pool.regionFilter, isEmpty);
    expect(pool.includeAll, isFalse);
    expect(pool.excludedNodeIds, isEmpty);
  });

  testWidgets('dynamic pool restores conditions; untouched save keeps them',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'pool-jp',
      name: '日本池',
      regionFilter: <String>['JP'],
      selectorType: SelectorType.failover,
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    // Filter is collapsed, but the condition tag stays visible.
    expect(find.text('地区·日本 JP'), findsOneWidget);
    expect(_key('node-template-tag-region-JP'), findsOneWidget);
    expect(find.textContaining('动态模式'), findsOneWidget);
    expect(find.textContaining('已选 2/3'), findsOneWidget);
    await _expandFilter(tester);
    expect(_autoJoinOn(tester), isTrue, reason: '动态池默认开');
    await _collapseFilter(tester);
    await _save(tester);
    final ExitPool pool = result()!.pool!;
    // Auto-join on: conditions are saved, not flattened.
    expect(pool.regionFilter, <String>['JP']);
    expect(pool.nodeIds, isEmpty);
    expect(pool.excludedNodeIds, isEmpty);
    expect(pool.selectorType, SelectorType.failover);
  });

  testWidgets('auto-join off: saving stores the checked set only',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'pool-jp',
      name: '日本池',
      regionFilter: <String>['JP'],
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    await _expandFilter(tester);
    await _tapVisible(tester, _key('node-template-auto-join'));
    expect(_autoJoinOn(tester), isFalse);
    expect(find.text('现在按勾选保存，不保存筛选条件，之后的新节点不会自动加入。'), findsOneWidget);
    await _save(tester);
    final ExitPool pool = result()!.pool!;
    expect(pool.nodeIds.toSet(), <String>{'jp1', 'jp2'});
    expect(pool.regionFilter, isEmpty);
    expect(pool.includeAll, isFalse);
  });

  testWidgets('auto-join on after filtering saves the conditions',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'pool-specified',
      name: '指定池',
      nodeIds: <String>['hk1'],
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    await _expandFilter(tester);
    await _tapVisible(tester, _key('node-template-chip-region-JP'));
    await _tapVisible(tester, _key('node-template-auto-join'));
    expect(_autoJoinOn(tester), isTrue);
    expect(find.textContaining('动态模式'), findsOneWidget);
    await _save(tester);
    final ExitPool pool = result()!.pool!;
    expect(pool.regionFilter, <String>['JP']);
    expect(pool.nodeIds, isEmpty);
    expect(pool.excludedNodeIds, isEmpty);
  });

  testWidgets('source + protocol conditions save as ids and wire names',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'pool-specified',
      name: '指定池',
      nodeIds: <String>['hk1'],
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    await _expandFilter(tester);
    // 来源 identity is the subscription id; 协议 matches the
    // row label (VLESS) and stores the wire name (vless).
    await _tapVisible(tester, _key('node-template-chip-source-subA'));
    await _tapVisible(tester, _key('node-template-chip-protocol-VLESS'));
    expect(find.textContaining('已选 1/3'), findsOneWidget);
    await _tapVisible(tester, _key('node-template-auto-join'));
    await _save(tester);
    final ExitPool pool = result()!.pool!;
    expect(pool.sourceSubscriptionIds, <String>['subA']);
    expect(pool.protocolFilter, <String>['vless']);
    expect(pool.nodeIds, isEmpty);
    expect(pool.excludedNodeIds, isEmpty);
  });

  testWidgets('manual check converts dynamic pool to a manual set',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'pool-jp',
      name: '日本池',
      regionFilter: <String>['JP'],
      selectorType: SelectorType.failover,
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    // Uncheck JP 02 by hand, then add HK 01 by hand.
    await _tapNode(tester, 'jp2');
    // The conversion is stated, the condition tag is gone.
    expect(find.textContaining('已切换为按勾选保存'), findsOneWidget);
    expect(_key('node-template-tag-region-JP'), findsNothing);
    expect(find.textContaining('现在按勾选保存'), findsOneWidget);
    await _expandFilter(tester);
    expect(_autoJoinOn(tester), isFalse, reason: '手动勾选自动关开关');
    await _collapseFilter(tester);
    await _tapNode(tester, 'hk1');
    await _save(tester);
    final ExitPool pool = result()!.pool!;
    expect(pool.nodeIds.toSet(), <String>{'jp1', 'hk1'});
    expect(pool.regionFilter, isEmpty);
    expect(pool.excludedNodeIds, isEmpty);
    expect(pool.selectorType, SelectorType.failover);
  });

  testWidgets('condition tag × recomputes; last × converts to manual',
      (WidgetTester tester) async {
    // 日本 + VLESS hits only JP 02.
    final ExitPool existing = ExitPool(
      id: 'pool-jp-vless',
      name: '日本VLESS池',
      regionFilter: <String>['JP'],
      protocolFilter: <String>['vless'],
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    expect(find.textContaining('已选 1/3'), findsOneWidget);
    expect(_key('node-template-tag-region-JP'), findsOneWidget);
    expect(find.text('协议·VLESS'), findsOneWidget);
    // Drop the protocol condition: remaining 日本 re-checks.
    await tester.tap(_key('node-template-tag-protocol-VLESS'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已选 2/3'), findsOneWidget);
    expect(find.textContaining('动态模式'), findsOneWidget);
    // Drop the last condition: checked set stays as a manual
    // set (the switch itself stays on until a condition is
    // tapped again), and saving stores the checked set.
    await tester.tap(_key('node-template-tag-region-JP'));
    await tester.pumpAndSettle();
    expect(find.textContaining('现在按勾选保存。点筛选条件会改成按条件保存'), findsOneWidget);
    expect(find.textContaining('已选 2/3'), findsOneWidget);
    await _save(tester);
    final ExitPool pool = result()!.pool!;
    expect(pool.nodeIds.toSet(), <String>{'jp1', 'jp2'});
    expect(pool.regionFilter, isEmpty);
    expect(pool.protocolFilter, isEmpty);
  });

  testWidgets('name condition re-checks hits; manual save clears it',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'pool-specified',
      name: '指定池',
      nodeIds: <String>['hk1'],
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    await _expandFilter(tester);
    await _tapVisible(tester, _key('node-template-name-include'));
    await tester.enterText(_key('node-template-name-include'), 'JP 02');
    await tester.pumpAndSettle();
    expect(find.textContaining('已选 1/3'), findsOneWidget);
    await _save(tester);
    final ExitPool pool = result()!.pool!;
    expect(pool.nodeIds, <String>['jp2']);
    expect(pool.nameKeywords, isEmpty);
  });

  testWidgets('mixed legacy pool: untouched save preserves the definition',
      (WidgetTester tester) async {
    // Dynamic 日本 ∪ 指定 HK − 排除 JP 02: checked shows the
    // effective members, and a rename-only save must not
    // flatten or drop any part of the stored definition.
    final ExitPool existing = ExitPool(
      id: 'pool-mixed',
      name: '混合池',
      regionFilter: <String>['JP'],
      nodeIds: <String>['hk1'],
      excludedNodeIds: <String>['jp2'],
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    expect(find.textContaining('已选 2/3'), findsOneWidget);
    expect(find.textContaining('不动成员保存'), findsOneWidget);
    await tester.enterText(_key('pool-editor-name'), '混合池2');
    await _save(tester);
    final ExitPool pool = result()!.pool!;
    expect(pool.name, '混合池2');
    expect(pool.regionFilter, <String>['JP']);
    expect(pool.nodeIds, <String>['hk1']);
    expect(pool.excludedNodeIds, <String>['jp2']);
  });

  testWidgets('unknown checked id survives a manual save',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'pool-ghost',
      name: '缺节点池',
      nodeIds: <String>['jp1', 'ghost'],
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    expect(find.textContaining('另有 1 个暂未出现的节点'), findsOneWidget);
    await _tapNode(tester, 'hk1');
    await _save(tester);
    expect(
      result()!.pool!.nodeIds.toSet(),
      <String>{'jp1', 'hk1', 'ghost'},
    );
  });

  testWidgets('includeAll pool: switch off saves the checked set',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'pool-all',
      name: '全部池',
      includeAll: true,
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    expect(find.textContaining('已选 3/3'), findsOneWidget);
    await _expandFilter(tester);
    expect(_autoJoinOn(tester), isTrue, reason: 'includeAll 是动态池');
    await _tapVisible(tester, _key('node-template-auto-join'));
    await _save(tester);
    final ExitPool pool = result()!.pool!;
    expect(pool.includeAll, isFalse);
    expect(pool.nodeIds.toSet(), <String>{'jp1', 'jp2', 'hk1'});
  });

  testWidgets('显示范围 cannot be saved as a dynamic condition',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'pool-specified',
      name: '指定池',
      nodeIds: <String>['jp1'],
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    await _expandFilter(tester);
    await _tapVisible(tester, _key('node-template-auto-join'));
    await _tapVisible(tester, _key('node-template-chip-scope-usable'));
    await _save(tester);
    // Refused out loud, sheet stays open: the pool model has
    // no stored 显示范围 field to save it into.
    expect(result(), isNull);
    expect(find.textContaining('存不成自动加入条件'), findsOneWidget);
    // Switch off and bulk-check instead: manual save works.
    await _tapVisible(tester, _key('node-template-auto-join'));
    await _collapseFilter(tester);
    await _tapVisible(tester, find.text('全选（当前列表）'));
    await _save(tester);
    expect(
      result()!.pool!.nodeIds.toSet(),
      <String>{'jp1', 'jp2', 'hk1'},
    );
  });

  testWidgets('validation blocks empty name and empty membership',
      (WidgetTester tester) async {
    final PoolEditorResult? Function() result = await _openEditor(tester);
    await _save(tester);
    expect(find.textContaining('起个名字'), findsOneWidget);
    expect(find.text('新建出口池'), findsOneWidget);
    await tester.enterText(_key('pool-editor-name'), '空池');
    await _save(tester);
    expect(find.textContaining('至少勾选一个节点'), findsOneWidget);
    expect(find.text('新建出口池'), findsOneWidget);
    // Switch on with no condition yet is a manual set, not a
    // save blocker by itself: still nothing checked, so the
    // empty-membership error stands.
    await _expandFilter(tester);
    await _tapVisible(tester, _key('node-template-auto-join'));
    await _save(tester);
    expect(find.textContaining('至少勾选一个节点'), findsOneWidget);
    await _collapseFilter(tester);
    await _tapNode(tester, 'jp1');
    await _save(tester);
    expect(result()!.pool!.nodeIds, <String>['jp1']);
  });

  testWidgets('manual 当前选中 is words, no dot; removal falls to first',
      (WidgetTester tester) async {
    final PoolEditorResult? Function() result = await _openEditor(tester);
    await tester.enterText(_key('pool-editor-name'), '手动池');
    await _tapVisible(tester, find.text('手动'));
    await _tapVisible(tester, find.text('全选（当前列表）'));
    // Banner states it; the row carries a word label; no
    // radio dot anywhere.
    expect(find.textContaining('当前选中：JP 01'), findsOneWidget);
    expect(_key('node-current-label-jp1'), findsOneWidget);
    expect(find.text('当前选中'), findsOneWidget);
    expect(
      find.text('走向：本机 → 本池当前选中（JP 01，手动固定）→ 目标'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.radio_button_checked), findsNothing);
    expect(find.byIcon(Icons.radio_button_unchecked), findsNothing);
    // Narrow to HK 01 only: the current landing follows, and
    // re-checking the JP nodes does not move it.
    await _tapNode(tester, 'jp1');
    await _tapNode(tester, 'jp2');
    expect(find.textContaining('当前选中：HK 01'), findsOneWidget);
    await _tapNode(tester, 'jp1');
    await _tapNode(tester, 'jp2');
    expect(find.textContaining('当前选中：HK 01'), findsOneWidget);
    // Removing the current node falls to the first checked,
    // visibly, before saving.
    await _tapNode(tester, 'hk1');
    expect(find.textContaining('当前选中：JP 01'), findsOneWidget);
    await _save(tester);
    final ExitPool pool = result()!.pool!;
    expect(pool.selectorType, SelectorType.manual);
    expect(pool.selectedNodeId, 'jp1');
    expect(pool.nodeIds.toSet(), <String>{'jp1', 'jp2'});
  });

  testWidgets('click口径： card tap toggles, 设为当前 button only, cancel discards',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'pool-click',
      name: '点击池',
      nodeIds: const <String>['jp1', 'jp2'],
      selectorType: SelectorType.manual,
      selectedNodeId: 'jp1',
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    expect(find.textContaining('当前选中：JP 01'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('node-template-set-current-jp2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('node-template-set-current-jp1')),
      findsNothing,
    );
    // Card-body tap on checked JP 02 unchecks it, current stays.
    await _tapVisible(tester, find.text('JP 02'));
    expect(find.textContaining('当前选中：JP 01'), findsOneWidget);
    // Re-check, then button moves current (editor-local only).
    await _tapVisible(tester, find.text('JP 02'));
    await _tapVisible(
      tester,
      find.byKey(const ValueKey<String>('node-template-set-current-jp2')),
    );
    expect(find.textContaining('当前选中：JP 02'), findsOneWidget);
    // Cancel: nothing persisted / returned.
    await _tapVisible(tester, find.text('取消'));
    expect(result(), isNull);
    expect(existing.selectedNodeId, 'jp1');
  });

  testWidgets('non-manual: chip is 手动落位, button 设为落位, save writes it',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'pool-landing',
      name: '落位池',
      nodeIds: const <String>['jp1', 'jp2'],
      selectorType: SelectorType.smart,
      selectedNodeId: 'jp1',
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    expect(find.textContaining('手动落位：JP 01'), findsOneWidget);
    expect(find.text('手动落位'), findsOneWidget);
    expect(find.text('当前选中'), findsNothing);
    await _tapVisible(
      tester,
      find.byKey(const ValueKey<String>('node-template-set-current-jp2')),
    );
    expect(find.textContaining('手动落位：JP 02'), findsOneWidget);
    await _save(tester);
    expect(result()!.pool!.selectorType, SelectorType.smart);
    expect(result()!.pool!.selectedNodeId, 'jp2');
  });

  testWidgets('showOnHome writes back; save bar order 删除池/取消/保存',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'pool-jp',
      name: '日本池',
      nodeIds: <String>['jp1'],
      showOnHome: false,
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    expect(find.text('显示在首页'), findsOneWidget);
    expect(
      find.text('仅控制首页其他路线显示，不影响默认卡。'),
      findsOneWidget,
    );
    expect(
      find.text('走向：本机 → 本池按测速选出的节点（手动落位 JP 01）→ 目标'),
      findsOneWidget,
    );
    final Finder homeSwitch = _key('pool-editor-show-on-home');
    expect(tester.widget<Switch>(homeSwitch).value, isFalse);
    // Save bar: 删除池 leftmost, 保存 rightmost.
    final double deleteDx = tester.getRect(find.text('删除池')).left;
    final double cancelDx = tester.getRect(find.text('取消')).left;
    final double saveDx = tester.getRect(find.text('保存')).left;
    expect(deleteDx < cancelDx, isTrue);
    expect(cancelDx < saveDx, isTrue);
    await _tapVisible(tester, homeSwitch);
    expect(tester.widget<Switch>(homeSwitch).value, isTrue);
    await _save(tester);
    expect(result()!.pool!.showOnHome, isTrue);
    // Membership untouched: stored definition preserved.
    expect(result()!.pool!.nodeIds, <String>['jp1']);
  });

  testWidgets('direct member: sentinel row, flow line, uncheck falls back',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'pool-direct',
      name: '直连池',
      nodeIds: <String>['jp1'],
      includeDirect: true,
      selectorType: SelectorType.manual,
      selectedNodeId: kDirectMemberId,
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    expect(find.textContaining('当前选中：直连 DIRECT'), findsOneWidget);
    expect(find.text('走向：本机 → 直连 DIRECT（不经代理）→ 目标'), findsOneWidget);
    final Finder sentinel = _key('node-template-sentinel-$kDirectMemberId');
    expect(sentinel, findsOneWidget);
    // Unchecking the sentinel removes the direct member and
    // the current landing falls to the first checked node.
    await _tapVisible(tester, sentinel);
    expect(find.textContaining('当前选中：JP 01'), findsOneWidget);
    await _save(tester);
    final ExitPool pool = result()!.pool!;
    expect(pool.includeDirect, isFalse);
    expect(pool.includeReject, isFalse);
    expect(pool.selectorType, SelectorType.manual);
    expect(pool.selectedNodeId, 'jp1');
    expect(pool.nodeIds, <String>['jp1']);
  });

  testWidgets('dynamic direct + region saves conditions and include flag',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'pool-jp-direct',
      name: '日本直连池',
      regionFilter: <String>['JP'],
      includeDirect: true,
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    expect(find.textContaining('已勾选 2 个节点 + 直连'), findsOneWidget);
    await _expandFilter(tester);
    await _tapVisible(tester, _key('node-template-chip-region-HK'));
    await _save(tester);
    final ExitPool pool = result()!.pool!;
    expect(pool.regionFilter, <String>['HK', 'JP']);
    expect(pool.includeDirect, isTrue);
    expect(pool.nodeIds, isEmpty);
    expect(pool.excludedNodeIds, isEmpty);
  });

  testWidgets('long list: save bar stays fixed at the bottom',
      (WidgetTester tester) async {
    final List<PoolEditorNode> many = <PoolEditorNode>[
      for (int i = 0; i < 30; i++)
        PoolEditorNode(
          id: 'n$i',
          name: 'JP ${i.toString().padLeft(2, '0')}',
          regionCode: 'JP',
          protocolLabel: 'VLESS',
          sourceName: '订阅A',
          sourceId: 'subA',
          protocolWire: 'vless',
        ),
    ];
    await _openEditor(
      tester,
      existing: ExitPool(
        id: 'pool-many',
        name: '长列表池',
        nodeIds: <String>['n0'],
      ),
      nodes: many,
    );
    // No scrolling: 删除池/取消/保存 are already on screen.
    expect(find.text('删除池'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    expect(find.text('保存'), findsOneWidget);
    final double saveBottom = tester.getRect(find.text('保存')).bottom;
    expect(saveBottom <= 844, isTrue);
  });

  testWidgets('chain pool editing preserves hops and members',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'chain-1',
      name: '中转链',
      nodeIds: <String>['hk1', 'jp1'],
      chainNodeIds: <String>['hk1', 'jp1'],
      selectorType: SelectorType.manual,
      selectedNodeId: 'jp1',
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    expect(find.textContaining('代理链在这里只改名称和测速网址，成员不动'), findsOneWidget);
    expect(
      find.text('走向：本机 → 本链逐跳中转（最后一跳 JP 01）→ 目标'),
      findsOneWidget,
    );
    expect(_key('node-template-auto-join'), findsNothing);
    expect(_key('pool-editor-current'), findsNothing);
    // 删除池入口保留在保存条最左；兜底说明是提醒卡大白话，
    // 没有假开关（模型无兜底跳过字段）。
    expect(find.text('删除池'), findsOneWidget);
    expect(_key('pool-editor-chain-reminder'), findsOneWidget);
    expect(find.textContaining('不会跳过那一跳硬连'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    await tester.enterText(_key('pool-editor-name'), '中转链2');
    await _save(tester);
    final ExitPool pool = result()!.pool!;
    expect(pool.name, '中转链2');
    expect(pool.chainNodeIds, <String>['hk1', 'jp1']);
    expect(pool.nodeIds, <String>['hk1', 'jp1']);
    expect(pool.selectedNodeId, 'jp1');
  });
}
