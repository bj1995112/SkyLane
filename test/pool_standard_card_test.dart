/// Unified pool head: 首页 / 策略 pool cards render through
/// PoolStandardCard (the proxy standard template) — pool name
/// + 展开文字， attribute badges, 当前 / 成员 / 测速 summary
/// with status stated once, bottom actions allocated
/// right-to-left with 更多 at the bottom-right. The embedded
/// expansion panel repeats neither the summary (no current
/// banner / 健康 recount) nor the bottom actions (no edit /
/// speed / set-default capsules), the scope note is stated
/// once, and the five mode segments sit in one row （一行五档）
/// with labels whole on phone width.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/widgets/common_widgets.dart';
import 'package:skylane/ui/widgets/pool_card.dart';
import 'package:skylane/ui/widgets/pool_expansion_panel.dart';
import 'package:skylane/ui/widgets/proxy_card_standard.dart';

ProxyNode _node(String id, String name) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-4000-8000-000000000001',
      region: 'JP',
    );

Future<void> _pump(WidgetTester tester, Widget child,
    {double width = 390}) async {
  tester.view.physicalSize = Size(width, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.page),
        child: child,
      ),
    ),
  ));
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'PoolStandardCard: standard head, summary once, bottom '
      'actions right-to-left with 更多 bottom-right',
      (WidgetTester tester) async {
    late PoolCardFields fields;
    await _pump(
      tester,
      Builder(builder: (BuildContext context) {
        fields = PoolCardFields.forPool(
          context,
          pool: ExitPool(id: 'pool-a', name: '流媒体池', includeAll: true),
          currentName: '日本 01',
          memberCount: 2,
          healthyCount: 2,
          profile: RoutingProfile(
            id: 'p1',
            name: '测试',
            pools: <ExitPool>[
              ExitPool(id: 'pool-a', name: '流媒体池', includeAll: true),
            ],
            policies: <FlowPolicy>[
              FlowPolicy(
                id: 'pol-1',
                name: '流媒体',
                flowClass: FlowClass(id: 'cls-1', name: '流媒体'),
                poolId: 'pool-a',
              ),
            ],
          ),
          timingLine: '08:00 已测 · 下次 08:15',
          regionCode: 'JP',
          latencyText: '60 ms',
          latencyColor: Colors.green,
        );
        return PoolStandardCard(
          kind: ProxyCardKind.pool,
          id: 'pool-a',
          fields: fields,
          expanded: false,
          onToggle: () {},
          primaryAction: ProxyCardPrimaryAction(
            label: '测速',
            onTap: () {},
          ),
          extraActions: <Widget>[
            PoolBottomAction(
              label: '编辑',
              onTap: () {},
            ),
          ],
          moreAction: SkyMoreActionsButton<String>(
            tooltip: '更多操作',
            onPressed: () {},
          ),
          content: const Text('内容段'),
          actions: const Text('操作段'),
        );
      }),
    );
    expect(tester.takeException(), isNull);
    // Title + expand capsule text + attribute badges.
    expect(find.text('流媒体池'), findsOneWidget);
    expect(find.text('展开'), findsOneWidget);
    expect(find.text('共用 · 1条'), findsOneWidget);
    expect(find.text('自动'), findsOneWidget);
    // Scroll queue one fact per line: 当前 (always first)
    // → 成员 → 健康 → 测速 (full timing incl. 下次） →
    // 最近变化. Folded shows the set 2 lines; each dwell
    // interval (3s) + transition rotates one line in.
    // 当前延迟 stays expanded-信息 detail.
    expect(find.textContaining('当前  日本 01'), findsOneWidget);
    expect(find.textContaining('成员  2节点'), findsOneWidget);
    expect(find.textContaining('健康'), findsNothing);
    expect(find.textContaining('测速  08:00 已测'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('健康  2'), findsOneWidget);
    expect(find.textContaining('当前  日本 01'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('测速  08:00 已测 · 下次 08:15'), findsOneWidget);
    expect(find.textContaining('当前延迟'), findsNothing);
    // 下区槽位：编辑/测速同行横排，更多
    // 最右下（dx 最大、dy 不高于其余）。按钮只文字：
    // 编辑无笔图标。
    expect(find.byIcon(Icons.edit_outlined), findsNothing);
    final Offset edit = tester.getCenter(find.text('编辑'));
    final Offset speed = tester.getCenter(find.text('测速'));
    final Offset more = tester.getCenter(find.text('更多'));
    // 精确下区顺序（更多最右下）由模板定版守；页面层
    // 守槽位齐全、都在下区同一行、各只一份。
    expect(edit.dx, greaterThan(195));
    expect(speed.dx, greaterThan(195));
    expect(more.dx, greaterThan(195));
    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('更多'), findsOneWidget);
  });

  testWidgets('unused pool: 未被使用 stated once (badge, not timing)',
      (WidgetTester tester) async {
    late PoolCardFields fields;
    await _pump(
      tester,
      Builder(builder: (BuildContext context) {
        final ExitPool pool =
            ExitPool(id: 'pool-idle', name: '闲置池', includeAll: true);
        fields = PoolCardFields.forPool(
          context,
          pool: pool,
          currentName: '日本 01',
          memberCount: 2,
          healthyCount: 0,
          profile: RoutingProfile(
            id: 'p1',
            name: '测试',
            pools: <ExitPool>[pool],
          ),
          timingLine: '未被使用 · 不测速',
          regionCode: 'JP',
          latencyText: '无',
          latencyColor: Colors.grey,
        );
        return const SizedBox.shrink();
      }),
    );
    expect(fields.badges.map((CardBadge b) => b.label), contains('未被使用'));
    expect(fields.timingLine, '不测速');
  });

  testWidgets(
      'embedded panel: no banner / capsules / scope repeat, '
      'mode segments one row of five without folding',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    final List<ProxyNode> nodes = <ProxyNode>[
      _node('n1', '日本 01'),
      _node('n2', '日本 02'),
    ];
    controller.state.manualNodes.addAll(nodes);
    controller.state.activeProfile = RoutingProfile(
      id: 'p1',
      name: '测试',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-a',
          name: '流媒体池',
          nodeIds: const <String>['n1', 'n2'],
          selectedNodeId: 'n1',
        ),
      ],
      policies: <FlowPolicy>[
        FlowPolicy(
          id: 'pol-1',
          name: '流媒体',
          flowClass: FlowClass(id: 'cls-1', name: '流媒体'),
          poolId: 'pool-a',
        ),
      ],
    );
    final EngineController engine = EngineController(app: controller);
    final ExitGroup group = exitGroupForPool(
      pool: engine.profile.poolById('pool-a')!,
      members: nodes,
      candidates: nodes,
      selectedNodeId: 'n1',
      ruleCount: 1,
      policiesEnabled: true,
    );
    await _pump(
      tester,
      PoolExpansionPanel(
        group: group,
        nodes: <ExitNode>[
          for (final ProxyNode n in nodes) exitNodeOf(n, sourceName: '手动添加'),
        ],
        isPool: true,
        connected: false,
        controller: controller,
        engine: engine,
        embeddedInStandardCard: true,
        onEditPool: () {},
        onSpeedTestGroup: () {},
      ),
    );
    expect(tester.takeException(), isNull);
    // Host card owns summary + bottom actions: panel repeats
    // neither the current banner nor the capsules.
    expect(find.text('本池当前节点'), findsNothing);
    expect(find.text('编辑'), findsNothing);
    expect(find.text('测速本池'), findsNothing);
    expect(find.text('设为默认出口'), findsNothing);
    // No member list: no locate, no member header, no rows.
    // Enable switch + edit-entry note stay.
    expect(find.text('定位当前'), findsNothing);
    expect(find.text('引用本池的规则参与匹配'), findsOneWidget);
    expect(find.text('池内节点'), findsNothing);
    expect(find.textContaining('池内节点 · 健康'), findsNothing);
    expect(find.text('搜索池内节点'), findsNothing);
    expect(find.textContaining('实际走向：本机 →'), findsOneWidget);
    // Scope note exactly once.
    expect(find.textContaining('共用出口：这里的修改会影响引用它的'), findsOneWidget);
    // Mode segments: one row of five （一行五档）, labels
    // whole on one line, left to right in mode order.
    final List<Offset> centers = <Offset>[
      for (final String label in <String>[
        '自动',
        '智能',
        '手动',
        '故障转移',
        '负载均衡',
      ])
        tester.getCenter(find.text(label)),
    ];
    for (int i = 1; i < centers.length; i++) {
      expect((centers[i].dy - centers[0].dy).abs(), lessThan(2),
          reason: 'segment $i on the same row');
      expect(centers[i].dx, greaterThan(centers[i - 1].dx),
          reason: 'segment $i right of segment ${i - 1}');
    }
    for (final String label in <String>['故障转移', '负载均衡']) {
      expect(tester.getSize(find.text(label)).height, lessThan(24),
          reason: label);
    }
  });

  testWidgets('standalone panel: banner + right-aligned capsules stay',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    final List<ProxyNode> nodes = <ProxyNode>[_node('n1', '日本 01')];
    controller.state.manualNodes.addAll(nodes);
    controller.state.activeProfile = RoutingProfile(
      id: 'p1',
      name: '测试',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-a',
          name: '流媒体池',
          nodeIds: const <String>['n1'],
          selectedNodeId: 'n1',
        ),
      ],
    );
    final EngineController engine = EngineController(app: controller);
    final ExitGroup group = exitGroupForPool(
      pool: engine.profile.poolById('pool-a')!,
      members: nodes,
      candidates: nodes,
      selectedNodeId: 'n1',
    );
    await _pump(
      tester,
      PoolExpansionPanel(
        group: group,
        nodes: <ExitNode>[
          for (final ProxyNode n in nodes) exitNodeOf(n, sourceName: '手动添加'),
        ],
        isPool: true,
        connected: false,
        controller: controller,
        engine: engine,
        onEditPool: () {},
        onSpeedTestGroup: () {},
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('本池当前节点'), findsOneWidget);
    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('测速本池'), findsOneWidget);
    expect(find.textContaining('共用出口：这里的修改会影响引用它的'), findsOneWidget);
    // Information only: member/health counts, flow, edit
    // entry — no list, no locate.
    expect(find.textContaining('成员 1 个 · 健康'), findsOneWidget);
    expect(find.textContaining('实际走向：本机 →'), findsOneWidget);
    expect(find.text('定位当前'), findsNothing);
    expect(find.text('搜索池内节点'), findsNothing);
    // Capsules hug the right edge, not the left (the last
    // capsule's right edge is past mid-width; 编辑 itself is
    // now just pen icon + two chars).
    final double speedRight = tester.getTopRight(find.text('测速本池')).dx;
    expect(speedRight, greaterThan(390 / 2));
    expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
  });
}
