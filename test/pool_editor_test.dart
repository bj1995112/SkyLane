// Widget tests for the unified exit-pool editor shared by
// 代理 → 分组 and 策略 → 出口池: every node individually selectable,
// dynamic region inclusion preserved with per-node exclusions,
// bulk actions, search/grouping, mode selection and validation.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/ui/widgets/pool_editor_sheet.dart';

const List<PoolEditorNode> _nodes = <PoolEditorNode>[
  PoolEditorNode(
    id: 'jp1',
    name: 'JP 01',
    regionCode: 'JP',
    protocolLabel: 'Shadowsocks',
    sourceName: '订阅A',
  ),
  PoolEditorNode(
    id: 'jp2',
    name: 'JP 02',
    regionCode: 'JP',
    protocolLabel: 'VLESS',
    sourceName: '订阅A',
  ),
  PoolEditorNode(
    id: 'hk1',
    name: 'HK 01',
    regionCode: 'HK',
    protocolLabel: 'Trojan',
    sourceName: '订阅B',
  ),
];

Future<PoolEditorResult? Function()> _openEditor(
  WidgetTester tester, {
  ExitPool? existing,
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
                nodes: _nodes,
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

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  for (int i = 0; i < 12 && finder.evaluate().isEmpty; i++) {
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await tester.pumpAndSettle();
  }
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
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
    await tester.enterText(
      find.byKey(const ValueKey<String>('pool-editor-name')),
      '我的池',
    );
    await _tapVisible(tester, find.text('智能'));
    // Individual picks across regions.
    await _tapVisible(
      tester,
      find.byKey(const ValueKey<String>('pool-node-jp1')),
    );
    await _tapVisible(
      tester,
      find.byKey(const ValueKey<String>('pool-node-hk1')),
    );
    expect(find.textContaining('已选 2/3'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final ExitPool pool = result()!.pool!;
    expect(pool.name, '我的池');
    expect(pool.selectorType, SelectorType.smart);
    expect(pool.nodeIds.toSet(), <String>{'jp1', 'hk1'});
    expect(pool.includeAll, isFalse);
    expect(pool.regionFilter, isEmpty);
  });

  testWidgets('bulk actions and search operate on the filtered list',
      (WidgetTester tester) async {
    final PoolEditorResult? Function() result = await _openEditor(tester);
    await tester.enterText(
      find.byKey(const ValueKey<String>('pool-editor-name')),
      '批量池',
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('pool-editor-search')),
      'JP',
    );
    await tester.pumpAndSettle();
    expect(find.text('HK 01'), findsNothing);
    await _tapVisible(tester, find.text('全选（当前列表）'));
    expect(find.textContaining('已选 2/3'), findsOneWidget);
    await _tapVisible(tester, find.text('反选'));
    expect(find.textContaining('已选 0/3'), findsOneWidget);
    await _tapVisible(tester, find.text('全选（当前列表）'));
    await tester.enterText(
      find.byKey(const ValueKey<String>('pool-editor-search')),
      '',
    );
    await tester.pumpAndSettle();
    // Grouping by subscription is available.
    await _tapVisible(tester, find.text('按订阅'));
    expect(find.text('订阅A'), findsOneWidget);
    expect(find.text('订阅B'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(result()!.pool!.nodeIds.toSet(), <String>{'jp1', 'jp2'});
  });

  testWidgets('editing a region pool: unchecking one node excludes only it',
      (WidgetTester tester) async {
    final ExitPool existing = ExitPool(
      id: 'pool-jp',
      name: '日本池',
      regionFilter: <String>['JP'],
      selectorType: SelectorType.failover,
    );
    final PoolEditorResult? Function() result =
        await _openEditor(tester, existing: existing);
    expect(find.text('编辑出口池'), findsOneWidget);
    expect(find.textContaining('已选 2/3'), findsOneWidget);
    // Drop JP 02 individually; add HK 01 explicitly.
    await _tapVisible(
      tester,
      find.byKey(const ValueKey<String>('pool-node-jp2')),
    );
    await _tapVisible(
      tester,
      find.byKey(const ValueKey<String>('pool-node-hk1')),
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final ExitPool pool = result()!.pool!;
    // Dynamic definition survives (future JP nodes still join),
    // the single opt-out is an exclusion, HK is an explicit pick.
    expect(pool.regionFilter, <String>['JP']);
    expect(pool.excludedNodeIds, <String>['jp2']);
    expect(pool.nodeIds, <String>['hk1']);
    expect(pool.selectorType, SelectorType.failover);
  });

  testWidgets('validation blocks empty name and empty membership',
      (WidgetTester tester) async {
    await _openEditor(tester);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.textContaining('起个名字'), findsOneWidget);
    expect(find.text('新建出口池'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey<String>('pool-editor-name')),
      '空池',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.textContaining('至少勾选一个节点'), findsOneWidget);
    expect(find.text('新建出口池'), findsOneWidget);
  });

  testWidgets('manual mode lets the user pin the current node',
      (WidgetTester tester) async {
    final PoolEditorResult? Function() result = await _openEditor(tester);
    await tester.enterText(
      find.byKey(const ValueKey<String>('pool-editor-name')),
      '手动池',
    );
    await _tapVisible(tester, find.text('手动'));
    await _tapVisible(tester, find.text('全选（当前列表）'));
    await _tapVisible(tester, find.byTooltip('设为手动节点').last);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final ExitPool pool = result()!.pool!;
    expect(pool.selectorType, SelectorType.manual);
    expect(pool.selectedNodeId, 'hk1');
  });

  testWidgets('chain pool editing preserves hops', (WidgetTester tester) async {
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
    expect(find.textContaining('代理链在这里'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey<String>('pool-editor-name')),
      '中转链2',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final ExitPool pool = result()!.pool!;
    expect(pool.name, '中转链2');
    expect(pool.chainNodeIds, <String>['hk1', 'jp1']);
    expect(pool.nodeIds, <String>['hk1', 'jp1']);
    expect(pool.selectedNodeId, 'jp1');
  });
}
