// Chain hop editor: every hop explicitly switches 池/节点 —
// node hops pick through the unified NodeTemplate (single),
// pool hops through the pool single-pick list stating current
// exit / mode / member count. 不用/跟随自带， dedup/cycle
// guards, delete/reorder all stay.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/core/models.dart';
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

  Future<void> pumpEditor(
    WidgetTester tester, {
    required List<ChainHop> initial,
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
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('pool hop: list states exit/mode/members, tap re-picks',
      (WidgetTester tester) async {
    await pumpEditor(tester, initial: <ChainHop>[const ChainHop.pool('front')]);
    // 不用/跟随/指定 + explicit 池/节点 toggle.
    expect(find.text('不用'), findsOneWidget);
    expect(find.text('跟随节点自带'), findsOneWidget);
    expect(find.text('指定前置'), findsOneWidget);
    expect(find.text('这一跳用：'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('chain-hop-kind-pool-0')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('chain-hop-kind-node-0')),
        findsOneWidget);
    // Pool rows: current exit / mode / member count.
    expect(find.text('选池（单选）'), findsOneWidget);
    expect(
      find.textContaining('当前选中：B节点 · 模式：手动 · 成员 1 个节点'),
      findsOneWidget,
    );
    expect(
      find.textContaining('当前选中：自动挑选（运行时决定） · 模式：自动 · 成员 2 个节点'),
      findsOneWidget,
    );
    // The exit pool itself is blocked with its reason.
    expect(find.textContaining('当前出口池，不能同时当前置'), findsOneWidget);
    expect(find.text('当前前置池'), findsOneWidget);
    // 失败走向提醒卡：与走向说明同名同口径，明说不跳过、无兜底跳过。
    expect(find.byKey(const ValueKey<String>('chain-hop-reminder-0')),
        findsOneWidget);
    expect(find.text('失败走向提醒'), findsOneWidget);
    expect(
      find.textContaining('第1跳用池「前置池」（当前选中「B节点」，模式：手动）：手动固定'),
      findsOneWidget,
    );
    expect(find.textContaining('不会跳过这一跳直达出口「出口池」'), findsOneWidget);
    expect(find.textContaining('也没有兜底跳过开关'), findsOneWidget);
    expect(find.text('第1跳（池「前置池」）'), findsOneWidget);
    expect(
      find.textContaining('出口走向：本机 → 第1跳（池「前置池」，当前选中「B节点」） → 出口「出口池」 → 目标'),
      findsOneWidget,
    );

    await tester.tap(
        find.byKey(const ValueKey<String>('chain-hop-pool-option-0-auto')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('第 1 跳 · 池「自动池」'), findsOneWidget);
    // Path diagram + 出口走向 sentence agree with the pick,
    // naming the pool's currently selected node.
    expect(find.text('第1跳（池「自动池」）'), findsOneWidget);
    expect(
      find.textContaining(
          '出口走向：本机 → 第1跳（池「自动池」，当前选中「自动挑选（运行时决定）」） → 出口「出口池」 → 目标'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('node hop: unified template single, dedup guard, none/inherit',
      (WidgetTester tester) async {
    await pumpEditor(
      tester,
      initial: <ChainHop>[
        const ChainHop.node('b'),
        const ChainHop.pool('front')
      ],
    );
    // Switch hop 1 stays node; expand its picker.
    await tester
        .tap(find.byKey(const ValueKey<String>('chain-hop-pick-node-0')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(NodeTemplate), findsOneWidget);
    expect(
      tester.widget<NodeTemplate>(find.byType(NodeTemplate)).mode,
      NodeTemplateMode.single,
    );
    expect(find.text('当前前置节点'), findsWidgets);

    // Pick C节点 for hop 1 (template search narrows the list).
    await tester.enterText(
      find.byKey(const ValueKey<String>('node-template-search')),
      'C节点',
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('C节点').last);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('第 1 跳 · 节点「C节点」'), findsOneWidget);
    expect(find.text('第1跳（节点「C节点」）'), findsOneWidget);
    expect(
      find.textContaining('第1跳用节点「C节点」：该节点失败时没有替补'),
      findsOneWidget,
    );

    // Hop 2 pool list: 前置池 already used there; switching
    // hop 2 to 节点 preselects an unused node (not C, no cycle).
    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('chain-hop-kind-node-1')));
    await tester
        .tap(find.byKey(const ValueKey<String>('chain-hop-kind-node-1')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('第 2 跳 · 节点「C节点」'), findsNothing);

    // 不用 / 跟随节点自带 remain per-hop choices.
    await tester.ensureVisible(find.text('不用').first);
    await tester.tap(find.text('不用').first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('第 1 跳 · 不用'), findsOneWidget);
    await tester.tap(find.text('跟随节点自带').first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('第 1 跳'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pool dedup: pool used by another hop is disabled with reason',
      (WidgetTester tester) async {
    await pumpEditor(
      tester,
      initial: <ChainHop>[
        const ChainHop.pool('front'),
        const ChainHop.pool('auto')
      ],
    );
    // Both hops list pools; each sees the other's pool blocked.
    expect(find.textContaining('已在其他跳使用，不能重复成环'), findsNWidgets(2));
    // Tapping the blocked row changes nothing.
    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('chain-hop-pool-option-1-front')));
    await tester.tap(
        find.byKey(const ValueKey<String>('chain-hop-pool-option-1-front')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('第 2 跳 · 池「自动池」'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('delete and reorder hops', (WidgetTester tester) async {
    await pumpEditor(
      tester,
      initial: <ChainHop>[
        const ChainHop.pool('front'),
        const ChainHop.node('c')
      ],
    );
    await tester
        .ensureVisible(find.byKey(const ValueKey<String>('chain-hop-up-1')));
    await tester.tap(find.byKey(const ValueKey<String>('chain-hop-up-1')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('第 1 跳 · 节点「C节点」'), findsOneWidget);
    expect(find.text('第1跳（节点「C节点」）'), findsOneWidget);
    expect(
      find.textContaining('第1跳用节点「C节点」：该节点失败时没有替补'),
      findsOneWidget,
    );
    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('chain-hop-delete-0')));
    await tester.tap(find.byKey(const ValueKey<String>('chain-hop-delete-0')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('第 2 跳'), findsNothing);
    expect(find.textContaining('第 1 跳 · 池「前置池」'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('deleted pool hop: stale row + reminder, never skipped',
      (WidgetTester tester) async {
    await pumpEditor(
      tester,
      initial: <ChainHop>[const ChainHop.pool('gone')],
    );
    expect(find.text('失效池（已删除，请重新选择）'), findsOneWidget);
    expect(find.text('第1跳（池「失效池」）'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('chain-hop-reminder-0')),
        findsOneWidget);
    expect(
      find.textContaining('第1跳存的池已被删除，这一跳保留为失效池'),
      findsOneWidget,
    );
    expect(find.textContaining('不会自动改选、也不会跳过这一跳'), findsOneWidget);
    expect(find.textContaining('保存会被拦下'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
