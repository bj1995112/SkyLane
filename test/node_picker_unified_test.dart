// Unified node-picking template + home other-route cards:
// - NodePickerList ordered multi-pick （代理链跳序） delegates to
//   NodeTemplate ordered mode (same template as single-choice).
// - SpecialNodePickerRow is the one DIRECT / REJECT row.
// - 首页其他路线 pool cards show 下次测速 for auto pools on
//   a full-width caption line, and manual pools never show
//   下次测速. 其他路线按 showOnHome 多池展示（默认全开，含
//   规则专属池）, no idle folding.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';
import 'package:skylane/ui/widgets/node_picker.dart';
import 'package:skylane/ui/widgets/node_template.dart';

ExitNode _exit(String id, String name, String region, int ms) => ExitNode(
      id: id,
      name: name,
      regionCode: region,
      regionName: region == 'JP' ? '日本' : '中国香港',
      city: '',
      protocol: 'VLESS',
      latencyMs: ms,
      jitterMs: 0,
      lossPercent: 0,
      score: 80,
      loadPercent: 0,
      uptimePercent: 0,
      downloadMbps: 0,
      uploadMbps: 0,
      exitIp: '',
      sourceName: '测试订阅',
      latencyLabel: ms <= 0 ? '未测速' : '$ms ms',
    );

ProxyNode _node(String id, String name, String region) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-0000-0000-00000000000$id',
      region: region,
    );

void main() {
  testWidgets('NodePickerList multi-pick: order chips + toggle callback',
      (WidgetTester tester) async {
    final List<String> order = <String>['jp1'];
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              return NodePickerList(
                nodes: <ExitNode>[
                  _exit('hk1', '香港 01', 'HK', 90),
                  _exit('jp1', '日本 01', 'JP', 60),
                  _exit('jp2', '日本 02', 'JP', 0),
                ],
                selectedId: null,
                maxHeight: 900,
                selectedOrder: List<String>.of(order),
                currentTitle: '已选跳序',
                locateLabel: '定位首跳',
                bannerSubtitle: order.isEmpty ? '尚未选跳' : order.join(' → '),
                onToggleSelected: (String id) => setState(() {
                  order.contains(id) ? order.remove(id) : order.add(id);
                }),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('已选跳序'), findsOneWidget);
    expect(
      tester.widget<NodeTemplate>(find.byType(NodeTemplate)).mode,
      NodeTemplateMode.ordered,
    );
    expect(find.text('第 1 跳'), findsOneWidget);
    expect(find.text('首跳'), findsOneWidget);
    // Search is part of the template in multi mode too.
    expect(find.byType(TextField), findsOneWidget);

    await tester.tap(find.text('香港 01').last);
    await tester.pump(const Duration(milliseconds: 300));
    expect(order, <String>['jp1', 'hk1']);
    expect(find.text('第 2 跳'), findsOneWidget);

    await tester.tap(find.text('日本 01').last);
    await tester.pump(const Duration(milliseconds: 300));
    expect(order, <String>['hk1']);
    expect(find.text('第 1 跳'), findsOneWidget);
    expect(find.text('第 2 跳'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('SpecialNodePickerRow: picked state + tap',
      (WidgetTester tester) async {
    bool tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SpecialNodePickerRow(
            rowKey: const ValueKey<String>('special-direct'),
            label: '直连 DIRECT',
            detail: '手动固定直连，不经代理',
            picked: true,
            onTap: () => tapped = true,
          ),
        ),
      ),
    );
    expect(find.text('直连 DIRECT'), findsOneWidget);
    // 选中态只说一次：勾选表示，不写已指定、无空单选圈。
    expect(find.text('已指定'), findsNothing);
    expect(find.byIcon(Icons.radio_button_unchecked), findsNothing);
    expect(find.byKey(const ValueKey<String>('special-picked-check')),
        findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('special-direct')));
    expect(tapped, isTrue);
  });

  testWidgets(
      'home other routes: proxy pool card, scroll queue rotates to 测速/下次, manual never',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    final List<ProxyNode> nodes = <ProxyNode>[
      _node('1', '香港 01', 'HK'),
      _node('2', '日本 01', 'JP'),
    ];
    // Nodes live in the app data layer (as in the real app) so
    // the kernel group report below does not wipe engine nodes
    // when it writes latencies back through the controller.
    controller.state.manualNodes.addAll(nodes);
    controller.recordLatencyOutcomes(
      <String, ({int? ms, String? error})>{
        '1': (ms: 90, error: null),
        '2': (ms: 60, error: null),
      },
      source: 'urltest',
    );
    controller.setHomeCards(<String>[HomeCards.exit, HomeCards.otherRoutes]);
    controller.setHomeExitCollapsed(false);
    controller.setHomeOtherRoutesCollapsed(false); // 本测试看其他路线卡，显式展开（默认折叠）
    FlowPolicy policy(String id, String poolId) => FlowPolicy(
          id: id,
          name: id,
          flowClass: FlowClass(id: 'class-$id', name: id),
          poolId: poolId,
        );
    engine.applyProfile(
      engine.profile.copyWith(
        finalPoolId: 'pool-proxy',
        finalDirect: false,
        pools: <ExitPool>[
          ExitPool(id: 'pool-proxy', name: 'Proxy', includeAll: true),
          ExitPool(id: 'pool-auto', name: '自动池', includeAll: true),
          ExitPool(
            id: 'pool-manual',
            name: '手动池',
            includeAll: true,
            selectorType: SelectorType.manual,
            selectedNodeId: '1',
          ),
        ],
        policies: <FlowPolicy>[
          policy('rule-auto', 'pool-auto'),
          policy('rule-manual', 'pool-manual'),
        ],
      ),
    );
    engine.setNodes(nodes);
    // Probe timing cites the node+URL ledger, not the latency
    // store: seed it through the real entry — a kernel urltest
    // group report for the rule's dedicated clone (rule-auto),
    // stamped now. The original 自动池/手动池 are unreferenced
    // residue routes on the home card.
    final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      KernelGroup(
        tag: 'rule-auto',
        type: 'urltest',
        selected: '日本 01',
        items: <KernelGroupItem>[
          KernelGroupItem(
            tag: '香港 01',
            type: 'vless',
            urlTestDelayMs: 90,
            urlTestTimeSec: nowSec,
          ),
          KernelGroupItem(
            tag: '日本 01',
            type: 'vless',
            urlTestDelayMs: 60,
            urlTestTimeSec: nowSec,
          ),
        ],
      ),
    ]));

    tester.view.physicalSize = const Size(780, 3600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: DashboardPage(
            engine: engine,
            controller: controller,
            exits: <ExitNode>[
              for (final ProxyNode node in nodes)
                exitNodeOf(
                  node,
                  sourceName: '测试订阅',
                  latency: controller.latencyOf(node.id),
                ),
            ],
            selectedExit: exitNodeOf(
              nodes[1],
              sourceName: '测试订阅',
              latency: controller.latencyOf(nodes[1].id),
            ),
            onToggleConnection: () async {},
            onExitSelected: (_) {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    // 其他路线按 showOnHome 展示：模板池与规则专属池都直接
    // 展示，没有闲置折叠行。
    expect(find.textContaining('闲置路线'), findsNothing);
    expect(find.byKey(const ValueKey<String>('exit-route-pool-pool-auto')),
        findsOneWidget);
    expect(tester.takeException(), isNull);

    Finder inRow(String key, Finder matching) => find.descendant(
          of: find.byKey(ValueKey<String>(key)),
          matching: matching,
        );

    // The rule cloned its own dedicated pool; the original
    // auto pool is stock residue: 未被使用 badge once, 测速
    // line only 不测速 (status stated once).
    // 滚动队列：当前→成员→健康→测速→最近变化，折叠先露
    // 当前/成员，健康/测速/下次轮换后才露。
    expect(
      inRow('exit-route-pool-pool-auto',
          find.textContaining('成员  2节点', findRichText: true)),
      findsOneWidget,
    );
    expect(
      inRow('exit-route-pool-pool-auto',
          find.textContaining('健康', findRichText: true)),
      findsNothing,
    );
    expect(
      inRow('exit-route-pool-pool-auto', find.text('未被使用')),
      findsOneWidget,
    );
    // 当前延迟 is expanded-信息 only (proxy caliber), never
    // in the folded scroll queue.
    expect(
      inRow('exit-route-pool-pool-auto', find.textContaining('当前延迟')),
      findsNothing,
    );
    // 两轮轮换（停留 3s + 过渡）后露健康/测速两行；
    // 克隆池测速行带完整 timing（已测 + 下次）。
    for (int i = 0; i < 2; i++) {
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 600));
    }
    final Finder autoDetail = inRow('exit-route-pool-pool-auto',
        find.textContaining('测速  不测速', findRichText: true));
    expect(autoDetail, findsOneWidget);
    expect(
      inRow('exit-route-pool-pool-auto',
          find.textContaining('健康', findRichText: true)),
      findsOneWidget,
    );
    expect(
      inRow('exit-route-pool-pool-rule-rule-auto',
          find.textContaining('已测', findRichText: true)),
      findsOneWidget,
    );
    expect(
      inRow('exit-route-pool-pool-rule-rule-auto',
          find.textContaining('下次 ', findRichText: true)),
      findsOneWidget,
    );
    // 滚动屏长行换行全文显示，不再单行省略裁切。
    expect(tester.widget<RichText>(autoDetail).maxLines, isNull);
    expect(tester.widget<RichText>(autoDetail).overflow,
        isNot(TextOverflow.ellipsis));

    // Manual other-route card: 同为未使用残留，测速行
    // 只说不测速，no 下次 anywhere in the card.
    expect(
      inRow('exit-route-pool-pool-manual',
          find.textContaining('下次', findRichText: true)),
      findsNothing,
    );
    expect(
      inRow('exit-route-pool-pool-manual', find.text('手动')),
      findsOneWidget,
    );
    expect(
      inRow('exit-route-pool-pool-manual',
          find.textContaining('测速  不测速', findRichText: true)),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
