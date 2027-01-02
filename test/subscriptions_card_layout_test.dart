// Card two-line layout regression: subscription / group / node
// names own their line (up to two lines) while chips, badges,
// counts and latency wrap below, so long names, two chips or a
// long host cannot squeeze each other into stubs. Group counts
// use the expanded-member caliber (allCandidateIds) and a group
// with no usable node shows 当前 无 instead of a phantom node.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart';

const String _subName = '示例机场订阅名称特别长特别长特别长特别长特别长';
const String _host = 'very-long-subscription-host-name-for-layout.example.com';
const String _groupName = '🇭🇰 香港高速专线分组名称很长很长很长很长';
const String _nodeName = '香港高速专线 01 | BGP | 流媒体解锁 | 晚高峰优化线路';

ProxyNode _node(String id, String name) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-4000-8000-000000000001',
      region: 'HK',
      subscriptionId: 'sub1',
    );

Future<void> _pump(WidgetTester tester) async {
  final AppController app = AppController();
  app.state.subscriptions.add(Subscription(
    id: 'sub1',
    name: _subName,
    url: 'https://$_host/sub?token=fake',
    nodes: <ProxyNode>[
      _node('n1', _nodeName),
      _node('n2', '香港高速专线 02 | BGP'),
      _node('n3', '香港高速专线 03 | BGP'),
    ],
    lastUpdatedAt: DateTime(2026, 12, 1, 9, 30),
  ));
  app.state.metaBySubscriptionId['sub1'] = SubscriptionMeta(
    formatLabel: 'Clash YAML',
    containsStrategy: true,
    fetchViaProxy: true,
  );
  app.state.nodeLatencies['n1'] =
      NodeLatency(latencyMs: 38, checkedAt: DateTime(2026, 12, 1));
  app.state.activeProfile = RoutingProfile(
    id: 'p1',
    name: '测试场景',
    pools: <ExitPool>[
      // 3 expanded members, 1 excluded -> count reads 3, not 2.
      ExitPool(
        id: 'pool-main',
        name: _groupName,
        nodeIds: <String>['n1', 'n2', 'n3'],
        excludedNodeIds: <String>['n3'],
        selectedNodeId: 'n1',
      ),
      ExitPool(id: 'pool-empty', name: '空分组', nodeIds: <String>[]),
      // Expanded member exists but every member is excluded:
      // count 1, current 无 (no phantom first node).
      ExitPool(
        id: 'pool-all-excluded',
        name: '全排除分组',
        nodeIds: <String>['n2'],
        excludedNodeIds: <String>['n2'],
        selectedNodeId: 'n2',
      ),
    ],
  );
  final EngineController engine = EngineController(app: app);

  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(
      body: SubscriptionsPage(
        controller: app,
        engine: engine,
        askImportScope: true,
        onAskImportScopeChanged: (_) {},
      ),
    ),
  ));
  await tester.pump(const Duration(milliseconds: 300));
}

Text _textOf(WidgetTester tester, String data) =>
    tester.widget<Text>(find.text(data).first);

void main() {
  setUpAll(() {
    const MethodChannel methods = MethodChannel('com.skylane.app/kernel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (MethodCall call) async => null);
    const MethodChannel events = MethodChannel('com.skylane.app/kernel_events');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, (MethodCall call) async => null);
  });

  testWidgets(
      'subscription card: name never truncated, chips wrap, host own line',
      (WidgetTester tester) async {
    await _pump(tester);
    expect(tester.takeException(), isNull);

    // Name is never truncated （定版） and not squeezed by
    // the rail / chips.
    expect(_textOf(tester, _subName).maxLines, isNull);
    // Rail (switch/handle/primary/more) owns the right
    // column; the name still gets a readable left column.
    expect(tester.getSize(find.text(_subName)).width, greaterThan(170));

    // Attribute chips wrap on their own line; the node
    // count is the scroll screen's first queue line.
    expect(find.text('含策略'), findsOneWidget);
    expect(find.text('代理拉取'), findsOneWidget);
    expect(find.text('Clash YAML'), findsOneWidget);
    expect(find.textContaining('节点数  3 个'), findsOneWidget);

    // Cards are collapsed by default; expand for host details.
    await tester.tap(find.text(_subName));
    await tester.pump(const Duration(milliseconds: 300));
    // Host alone on its line, not sharing with format / count,
    // and wraps in full (no two-line cap cutting a long host).
    expect(_textOf(tester, _host).maxLines, isNull);
    expect(find.textContaining('$_host ·'), findsNothing);

    // Menu entry retained.
    await tester.ensureVisible(find.byType(PopupMenuButton<String>));
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    expect(find.text('重命名'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('group card: name/badges split, expanded count, 当前 无',
      (WidgetTester tester) async {
    await _pump(tester);
    await tester.tap(find.text('出口 · 3'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);

    // Unified pool card: pool names wrap in full, never ellipsize;
    // badges sit in their own row below and never steal name width.
    expect(_textOf(tester, _groupName).maxLines, isNull);
    expect(tester.getSize(find.text(_groupName)).width, greaterThan(100));
    // Pool badge reads the bare pool mode (no 默认· prefix).
    expect(find.text('自动'), findsWidgets);
    // 屏高固定设定 2 行：长当前名换行占满两视觉行，
    // 成员行等续行滚入后才露（不再撑高到三行）。
    expect(find.textContaining('3节点'), findsNothing);
    await tester.pump(const Duration(milliseconds: 3100));
    await tester.pump(const Duration(milliseconds: 700));
    // Expanded-member caliber: 3 members (1 excluded), not 2 usable.
    expect(find.textContaining('3节点'), findsOneWidget);
    // 已排除是明细，进展开信息；折叠摘要成员只说节点数。
    expect(find.textContaining('已排除 1'), findsNothing);
    expect(find.textContaining('当前  $_nodeName'), findsOneWidget);
    // Pool summary is 当前/成员/测速； current latency
    // lives in expanded 信息， not the folded summary.
    expect(find.text('38 ms'), findsNothing);
    expect(find.textContaining('测速'), findsWidgets);

    // Empty group and all-excluded group: no phantom current
    // node. Template cards are taller, so scroll the last
    // group into the lazy list before asserting its count.
    expect(find.textContaining('0节点'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('全排除分组'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('1节点'), findsOneWidget);
    expect(find.textContaining('当前  无'), findsWidgets);
    // No bare 延迟 无 repeating 当前 无 (status stated once).
    expect(find.text('无'), findsNothing);
    expect(find.textContaining('测速'), findsWidgets);

    // Expand entry retained; expansion is information only
    // (no member list to match the count against).
    await tester.ensureVisible(find.text(_groupName));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text(_groupName));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.text('编辑'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 300));
    // Shared pool expansion panel (same as 策略 → 出口池）:
    // 编辑出口池 in the bottom bar, no delete capsule
    // (deleting lives only in the editor sheet), and no
    // member list: no node rows / search / locate, just
    // information + the edit-entry note.
    expect(find.text('编辑'), findsWidgets);
    expect(find.text('测速本池'), findsNothing);
    expect(find.text('搜索池内节点'), findsNothing);
    expect(find.text('定位当前'), findsNothing);
    expect(find.textContaining('实际走向：本机 →'), findsWidgets);
    expect(find.byIcon(Icons.more_horiz), findsNothing);
    expect(find.text('删除出口池'), findsNothing);
    // No member rows: other members' names appear nowhere
    // in the expansion (the current name lives in the
    // summary, scrolled out of the lazy list here).
    expect(find.text('香港高速专线 03 | BGP'), findsNothing);
  });

  testWidgets('node row: name wraps in full, protocol line too',
      (WidgetTester tester) async {
    await _pump(tester);
    await tester.tap(find.text('全部 · 3'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);

    expect(_textOf(tester, _nodeName).maxLines, isNull);
    // Two rendered lines at 360dp, not a single-line stub.
    expect(tester.getSize(find.text(_nodeName).first).height, greaterThan(36));
    // NodeTemplate list reserves a 52dp rail for the floating
    // locate/jump capsule, so the name column is narrower
    // than the pre-template list; it still wraps in full at
    // a readable width instead of squeezing to a stub.
    expect(tester.getSize(find.text(_nodeName).first).width, greaterThan(110));
    // Protocol is the node scroll queue's first line
    // （协议 → 延迟 → 来源 → 所属池当前）; long lines wrap
    // in full, never ellipsis-cropped.
    expect(find.textContaining('协议  VLESS'), findsWidgets);
    final Text protocol =
        tester.widget<Text>(find.textContaining('协议  VLESS').first);
    expect(protocol.maxLines, isNull);
    expect(protocol.overflow, isNot(TextOverflow.ellipsis));
    expect(protocol.textSpan!.toPlainText(), '协议  VLESS');
  });
}
