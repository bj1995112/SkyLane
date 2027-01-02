// Chain hop editor (redesigned): every hop directly chooses
// 经过池 / 指定节点 — no 不用 / 跟随节点自带 / 指定前置 tier.
// Node hops pick through the unified NodeTemplate (single),
// pool hops collapse to current pool + 更换. The exit own front
// is one tail switch; the live path names the current node (or
// 待选节点); failure is one line per hop; delete lives in 更多
// with undo; 测整条链 probes each current node directly.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/node_probe.dart' show ProbeResult;
import 'package:skylane/ui/widgets/chain_hops_editor.dart';
import 'package:skylane/ui/widgets/node_template.dart';

ProxyNode _node(String id, String name) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-4000-8000-000000000001',
      region: 'JP',
    );

void main() {
  final List<ProxyNode> nodes = <ProxyNode>[
    _node('a', 'A节点'),
    _node('b', 'B节点'),
    _node('c', 'C节点'),
  ];
  final List<ExitPool> pools = <ExitPool>[
    ExitPool(id: 'exit', name: '出口池', nodeIds: <String>['a']),
    ExitPool(
      id: 'front',
      name: '前置池',
      nodeIds: <String>['b'],
      selectorType: SelectorType.manual,
      selectedNodeId: 'b',
    ),
    ExitPool(id: 'auto', name: '自动池', nodeIds: <String>['a', 'c']),
  ];

  Future<List<ChainHop> Function()> pumpEditor(
    WidgetTester tester, {
    required List<ChainHop> initial,
    Future<ProbeResult> Function(ProxyNode node)? probe,
  }) async {
    List<ChainHop> hops = List<ChainHop>.of(initial);
    tester.view.physicalSize = const Size(390, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              return SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: ChainHopsEditor(
                  enabled: true,
                  onEnabledChanged: (_) {},
                  hops: hops,
                  onHopsChanged: (List<ChainHop> next) =>
                      setState(() => hops = next),
                  pools: pools,
                  membersOf: (ExitPool pool) => <ProxyNode>[
                    for (final String id in pool.nodeIds)
                      nodes.firstWhere((ProxyNode n) => n.id == id),
                  ],
                  nodes: nodes,
                  exitLabel: '出口池',
                  selfFrontNames: const <String>['C节点'],
                  exitPoolId: 'exit',
                  chainProbeNode: probe ??
                      (ProxyNode node) async =>
                          const ProbeResult(latencyMs: 10),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    return () => hops;
  }

  testWidgets('pool hop: collapsed current, precise path, expand re-picks',
      (WidgetTester tester) async {
    await pumpEditor(tester, initial: <ChainHop>[const ChainHop.pool('front')]);
    // Direct two-way choice; the old three tiers are gone.
    expect(find.text('经过池'), findsOneWidget);
    expect(find.text('指定节点'), findsOneWidget);
    expect(find.text('不用'), findsNothing);
    expect(find.text('跟随节点自带'), findsNothing);
    expect(find.text('指定前置'), findsNothing);
    expect(find.byKey(const ValueKey<String>('chain-hop-kind-pool-0')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('chain-hop-kind-node-0')),
        findsOneWidget);
    // Collapsed: only the current pool + 更换, no full list.
    expect(find.textContaining('当前池：前置池 · 当前选中 B节点'), findsOneWidget);
    expect(find.text('选池（单选）'), findsNothing);
    expect(find.byKey(const ValueKey<String>('chain-hop-pool-option-0-auto')),
        findsNothing);
    // Path is precise to the current node; no repeated sentence,
    // no failure card — one small line instead.
    expect(find.text('第1跳 · B节点（经过池「前置池」）'), findsOneWidget);
    expect(find.textContaining('出口走向：'), findsNothing);
    expect(find.byKey(const ValueKey<String>('chain-hop-reminder-0')),
        findsNothing);
    expect(find.text('失败走向提醒'), findsNothing);
    expect(
      find.textContaining('手动固定：当前节点断开不会自动换池内其他成员'),
      findsOneWidget,
    );
    expect(find.textContaining('池全不可用时整链断开，不跳过这一跳'), findsOneWidget);

    await tester
        .tap(find.byKey(const ValueKey<String>('chain-hop-pick-pool-0')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('选池（单选）'), findsOneWidget);
    expect(
      find.textContaining('当前选中：B节点 · 模式：手动 · 成员 1 个节点'),
      findsOneWidget,
    );
    expect(
      find.textContaining('当前选中：自动挑选（运行时决定） · 模式：自动 · 成员 2 个节点'),
      findsOneWidget,
    );
    expect(find.textContaining('当前出口池，不能同时当前置'), findsOneWidget);
    expect(find.text('当前池'), findsOneWidget);

    await tester.tap(
        find.byKey(const ValueKey<String>('chain-hop-pool-option-0-auto')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('第 1 跳 · 经过池「自动池」'), findsOneWidget);
    // Auto pool without a resolved current node: 待选节点, and
    // the picker collapses back to current + 更换.
    expect(find.text('第1跳 · 自动池 · 待选节点'), findsOneWidget);
    expect(find.text('选池（单选）'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('node hop: unified template, dedup, tail switch encoding',
      (WidgetTester tester) async {
    final List<ChainHop> Function() hopsOf = await pumpEditor(
      tester,
      initial: <ChainHop>[
        const ChainHop.node('b'),
        const ChainHop.pool('front')
      ],
    );
    await tester
        .tap(find.byKey(const ValueKey<String>('chain-hop-pick-node-0')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(NodeTemplate), findsOneWidget);
    expect(
      tester.widget<NodeTemplate>(find.byType(NodeTemplate)).mode,
      NodeTemplateMode.single,
    );
    expect(find.text('当前节点'), findsWidgets);

    await tester.enterText(
      find.byKey(const ValueKey<String>('node-template-search')),
      'C节点',
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('C节点').last);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('第 1 跳 · 指定节点「C节点」'), findsOneWidget);
    expect(find.text('第1跳 · C节点（指定节点）'), findsOneWidget);
    expect(
      find.textContaining('指定节点断开时没有替补，整链在这一跳断开'),
      findsOneWidget,
    );

    // Switching hop 2 to 指定节点 preselects an unused node.
    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('chain-hop-kind-node-1')));
    await tester
        .tap(find.byKey(const ValueKey<String>('chain-hop-kind-node-1')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('第 2 跳 · 指定节点「C节点」'), findsNothing);
    expect(
        hopsOf().map((ChainHop h) => h.encode), <String>['node::c', 'node::a']);

    // Tail switch: on appends one inherit hop, off removes it.
    await tester.ensureVisible(find.text('带上出口自带前置'));
    await tester
        .tap(find.byKey(const ValueKey<String>('chain-tail-inherit-switch')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(hopsOf().map((ChainHop h) => h.encode),
        <String>['node::c', 'node::a', 'inherit::']);
    expect(find.text('出口自带前置「C节点」'), findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey<String>('chain-tail-inherit-switch')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
        hopsOf().map((ChainHop h) => h.encode), <String>['node::c', 'node::a']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pool dedup: used pool disabled naming its hop',
      (WidgetTester tester) async {
    await pumpEditor(
      tester,
      initial: <ChainHop>[
        const ChainHop.pool('front'),
        const ChainHop.pool('auto')
      ],
    );
    await tester
        .tap(find.byKey(const ValueKey<String>('chain-hop-pick-pool-1')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('已在第 1 跳使用，不能重复'), findsOneWidget);
    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('chain-hop-pool-option-1-front')));
    await tester.tap(
        find.byKey(const ValueKey<String>('chain-hop-pool-option-1-front')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('第 2 跳 · 经过池「自动池」'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('drag reorder, delete via 更多 with undo',
      (WidgetTester tester) async {
    final List<ChainHop> Function() hopsOf = await pumpEditor(
      tester,
      initial: <ChainHop>[
        const ChainHop.pool('front'),
        const ChainHop.node('c')
      ],
    );
    expect(
        find.byKey(const ValueKey<String>('chain-hop-drag-0')), findsOneWidget);
    // Drag handle reorders directly (no up/down arrows on card).
    await tester
        .ensureVisible(find.byKey(const ValueKey<String>('chain-hop-drag-1')));
    final TestGesture gesture = await tester.startGesture(tester
        .getCenter(find.byKey(const ValueKey<String>('chain-hop-drag-1'))));
    await tester.pump(const Duration(milliseconds: 100));
    for (int i = 0; i < 13; i++) {
      await gesture.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.textContaining('第 1 跳 · 指定节点「C节点」'), findsOneWidget);
    expect(find.text('第1跳 · C节点（指定节点）'), findsOneWidget);

    await tester
        .ensureVisible(find.byKey(const ValueKey<String>('chain-hop-more-0')));
    await tester.tap(find.byKey(const ValueKey<String>('chain-hop-more-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('chain-hop-delete-0')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('第 2 跳'), findsNothing);
    expect(find.text('已删除第 1 跳'), findsOneWidget);
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(hopsOf().map((ChainHop h) => h.encode),
        <String>['node::c', 'pool:front:']);
    expect(find.textContaining('第 2 跳'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('deleted pool hop: stale, one line, never skipped',
      (WidgetTester tester) async {
    await pumpEditor(
      tester,
      initial: <ChainHop>[const ChainHop.pool('gone')],
    );
    expect(find.text('第1跳 · 失效池（已删除）'), findsOneWidget);
    expect(find.textContaining('当前池：失效池（已删除）'), findsOneWidget);
    expect(
      find.textContaining('这一跳的池已被删除，已原样保留'),
      findsOneWidget,
    );
    expect(find.textContaining('保存前不会自动跳过'), findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey<String>('chain-hop-pick-pool-0')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('失效池（已删除，请重新选择）'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('legacy middle inherit shown, normalized only on edit',
      (WidgetTester tester) async {
    final List<ChainHop> Function() hopsOf = await pumpEditor(
      tester,
      initial: <ChainHop>[
        const ChainHop.inherit(),
        const ChainHop.node('b'),
        const ChainHop.inherit(),
      ],
    );
    expect(find.text('自带前置（旧）'), findsOneWidget);
    expect(find.text('出口自带前置「C节点」'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('chain-legacy-inherit-notice')),
        findsOneWidget);
    // Untouched: stored hops stay exactly as opened.
    expect(hopsOf().map((ChainHop h) => h.encode),
        <String>['inherit::', 'node::b', 'inherit::']);
    // An explicit edit normalizes to concrete + tail switch.
    await tester.ensureVisible(find.text('带上出口自带前置'));
    await tester
        .tap(find.byKey(const ValueKey<String>('chain-tail-inherit-switch')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(hopsOf().map((ChainHop h) => h.encode), <String>['node::b']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('add hop directly chooses, test whole chain probes per hop',
      (WidgetTester tester) async {
    await pumpEditor(
      tester,
      initial: <ChainHop>[const ChainHop.pool('front')],
      probe: (ProxyNode node) async => node.id == 'b'
          ? const ProbeResult(latencyMs: 30)
          : const ProbeResult(error: '连接超时'),
    );
    await tester
        .ensureVisible(find.byKey(const ValueKey<String>('chain-hop-add')));
    await tester.tap(find.byKey(const ValueKey<String>('chain-hop-add')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('第 2 跳 · 指定节点「A节点」'), findsOneWidget);

    await tester
        .ensureVisible(find.byKey(const ValueKey<String>('chain-test-all')));
    await tester.tap(find.byKey(const ValueKey<String>('chain-test-all')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('30 ms'), findsOneWidget);
    expect(find.textContaining('第 2 跳未测通'), findsOneWidget);
    expect(find.textContaining('逐跳直连 TCP 估算，不是经链实测'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
