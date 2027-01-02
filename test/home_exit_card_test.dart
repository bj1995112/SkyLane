// Home default-exit card: directly PoolStandardCard, the
// exact exit-pool card other routes / proxy render (same
// size/fields/functions, no home variant).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/home_cards.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/dashboard_page.dart';
import 'package:skylane/ui/widgets/common_widgets.dart';

ProxyNode _node(String id, String name, String region) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-0000-0000-00000000000$id',
      region: region,
    );

NodeLatency _latency(List<int?> samples) => NodeLatency(
      latencyMs: samples.last,
      checkedAt: DateTime(2026, 12, 29),
      source: 'urltest',
      history: <NodeLatencySample>[
        for (int i = 0; i < samples.length; i++)
          NodeLatencySample(
            checkedAt: DateTime(2026, 12, 29, 0, i),
            latencyMs: samples[i],
            source: 'urltest',
            error: samples[i] == null ? '超时' : null,
          ),
      ],
    );

void main() {
  test('smart score: failure rate drags a fast-but-flaky node down', () {
    final NodeLatency steady = _latency(<int?>[100, 110, 105, 100]);
    final NodeLatency flaky = _latency(<int?>[60, null, 55, null, 60]);
    final NodeLatency dead = _latency(<int?>[null, null]);
    final NodeLatency untested = NodeLatency();

    expect(steady.failureRate, 0);
    expect(flaky.failureRate, closeTo(0.4, 0.001));
    expect(dead.failureRate, 1);
    expect(untested.failureRate, isNull);
    expect(untested.smartScore, isNull);
    expect(dead.smartScore, 0);
    // Flaky is faster on average yet scores below the steady node.
    expect(flaky.smartScore, lessThan(steady.smartScore!));
    expect(steady.smartScore, greaterThan(80));
    // Latest failure caps the score even with good history.
    final NodeLatency justDied = _latency(<int?>[80, 85, null]);
    expect(justDied.smartScore, lessThanOrEqualTo(35));
  });

  test('pool probe timing reads settings; manual pool has no next probe', () {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    addTearDown(() {
      engine.dispose();
      controller.dispose();
    });
    final ExitPool pool =
        engine.profile.pools.firstWhere((ExitPool p) => p.id == 'pool-proxy');
    expect(engine.poolProbeTiming(pool).interval, const Duration(minutes: 15));
    expect(engine.poolProbeTiming(pool).toleranceMs, 50);
    controller.settings.urltestIntervalMinutes = 20;
    controller.settings.urltestToleranceMs = 80;
    expect(engine.poolProbeTiming(pool).interval, const Duration(minutes: 20));
    expect(engine.poolProbeTiming(pool).toleranceMs, 80);
    engine.setPoolSelector(pool.id,
        selectorType: SelectorType.manual, selectedNodeId: 'node-1');
    final ExitPool manual =
        engine.profile.pools.firstWhere((ExitPool p) => p.id == pool.id);
    // Simple group model: the pool IS the group — manual pool
    // means no automatic next probe for any bound rule.
    expect(engine.poolProbeTiming(manual).nextProbeAt, isNull);
    expect(engine.poolSelectionChangedAt(manual)?.nodeId, 'node-1');
    expect(engine.poolSelectionChangedAt(manual)?.exactSwitch, isTrue);
  });

  testWidgets('exit card: standard pool card, manual pin via editor',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    final List<ProxyNode> nodes = <ProxyNode>[
      _node('1', '香港 01', 'HK'),
      _node('2', '日本 01', 'JP'),
      _node('3', '美国 01', 'US'),
    ];
    controller.recordLatencyOutcomes(
      <String, ({int? ms, String? error})>{
        '1': (ms: 90, error: null),
        '2': (ms: 60, error: null),
        '3': (ms: 180, error: null),
      },
      source: 'urltest',
    );
    controller.setHomeCards(<String>[HomeCards.exit, HomeCards.otherRoutes]);
    controller.setHomeExitCollapsed(false);
    controller.setHomeOtherRoutesCollapsed(false); // 本测试看其他路线卡，显式展开（默认折叠）
    // After controller writes: its notify syncs engine nodes from
    // the (empty) data layer, so seed engine nodes last.
    engine.setNodes(nodes);

    ExitNode? picked;
    tester.view.physicalSize = const Size(780, 3000);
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
              nodes.first,
              sourceName: '测试订阅',
              latency: controller.latencyOf(nodes.first.id),
            ),
            onToggleConnection: () async {},
            onExitSelected: (ExitNode exit) {
              picked = exit;
              // No controller write here: it would sync engine
              // nodes from the empty data layer in this harness.
              engine.setPoolSelector(
                'pool-proxy',
                selectorType: SelectorType.manual,
                selectedNodeId: exit.id,
              );
            },
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    ExitPool pool() =>
        engine.profile.pools.firstWhere((ExitPool p) => p.id == 'pool-proxy');

    // Auto by default: simplified card, predicted fastest,
    // mode note reads interval/tolerance from settings.
    expect(pool().selectorType, SelectorType.auto);
    expect(find.text('默认出口'), findsOneWidget);
    // Default exit is the standard pool card itself: pool
    // name titles it, 默认出口 is an attribute badge, summary
    // 当前 / 成员 / 测速, expanded 信息→操作→内容 with the
    // shared pool panel. No home variant (no home style
    // menu / tiles / mode note / 换节点 copy).
    final Finder defaultCard =
        find.byKey(const ValueKey<String>('home-exit-card'));
    expect(defaultCard, findsOneWidget);
    expect(find.descendant(of: defaultCard, matching: find.text('兜底池')),
        findsOneWidget);
    // 展开态滚动屏全显：当前/成员/健康都是富文本行
    // （标题+两空格+值）。
    expect(
        find.descendant(
            of: defaultCard,
            matching: find.textContaining('当前  日本 01', findRichText: true)),
        findsOneWidget);
    expect(find.descendant(of: defaultCard, matching: find.text('默认出口')),
        findsOneWidget);
    expect(
        find.descendant(
            of: defaultCard,
            matching: find.textContaining('成员  3节点', findRichText: true)),
        findsOneWidget);
    expect(
        find.descendant(
            of: defaultCard,
            matching: find.textContaining('健康  3', findRichText: true)),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('home-exit-style-menu')),
        findsNothing);
    expect(find.byKey(const ValueKey<String>('home-exit-mode-note')),
        findsNothing);
    expect(find.text('换节点'), findsNothing);
    // Same bottom/ops actions as every pool card + one-line
    // flow explanation without repeating the current node.
    expect(find.descendant(of: defaultCard, matching: find.text('编辑')),
        findsOneWidget);
    expect(find.descendant(of: defaultCard, matching: find.text('已是默认出口')),
        findsOneWidget);
    expect(
        find.descendant(
            of: defaultCard, matching: find.textContaining('实际走向：本机 →')),
        findsOneWidget);
    expect(find.textContaining('预计 · 延迟最低'), findsWidgets);
    expect(find.text('最快节点'), findsNothing);
    expect(find.text('全部路线'), findsNothing);

    // Mode lives in the shared panel segment (same as proxy
    // pool card); switching mode there/engine reflects here.
    engine.setPoolSelector('pool-proxy', selectorType: SelectorType.smart);
    await tester.pump(const Duration(milliseconds: 400));
    expect(pool().selectorType, SelectorType.smart);
    expect(find.textContaining('预计 · 界面评分最高（内核按延迟选）'), findsWidgets);

    engine.setPoolSelector('pool-proxy',
        selectorType: SelectorType.manual, selectedNodeId: '2');
    await tester.pump(const Duration(milliseconds: 400));
    expect(pool().selectorType, SelectorType.manual);
    expect(pool().selectedNodeId, '2');

    // No member rows in the expanded card; pinning 美国 01
    // goes through 编辑出口池 (tap 设为当前 on its checked
    // row there, then save).
    expect(find.descendant(of: defaultCard, matching: find.text('美国 01')),
        findsNothing);
    expect(
        find.descendant(
            of: defaultCard, matching: find.textContaining('实际走向：本机 →')),
        findsOneWidget);
    final Finder editEntry =
        find.descendant(of: defaultCard, matching: find.text('编辑'));
    await tester.ensureVisible(editEntry);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(editEntry);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.ensureVisible(find.text('美国 01').last);
    await tester.pump(const Duration(milliseconds: 300));
    // 点击统一口径：点卡只切换勾选，设当前点下区按钮。
    final Finder setCurrent =
        find.byKey(const ValueKey<String>('node-template-set-current-3'));
    await tester.ensureVisible(setCurrent);
    await tester.pumpAndSettle();
    // 右下悬浮胶囊盖住按钮右半，点按钮左边缘。
    final Rect setCurrentRect = tester.getRect(setCurrent);
    await tester
        .tapAt(Offset(setCurrentRect.left + 4, setCurrentRect.center.dy));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('当前选中：美国 01'), findsOneWidget);
    await tester.ensureVisible(find.text('保存').last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('保存').last);
    await tester.pump(const Duration(milliseconds: 600));
    expect(pool().selectorType, SelectorType.manual);
    expect(pool().selectedNodeId, '3');
    // The editor writes the pool directly; onExitSelected
    // is not the pin path any more.
    expect(picked, isNull);

    engine.setPoolSelector('pool-proxy', selectorType: SelectorType.auto);
    await tester.pump(const Duration(milliseconds: 400));
    expect(pool().selectorType, SelectorType.auto);
  });

  testWidgets('exit card: long names fit 360 width, no member rows',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    const String longName = '🇭🇰 香港超长节点名称用于测试窄屏两行显示完整内容 ✨✨✨ 专线入口节点';
    const String longSource = '这是一个非常长的订阅来源名称用于测试来源单独一行完整显示';
    const String longPool = '这是一个非常长的出口池名称用于测试芯片不被卡片裁掉';
    const String longScene = '这是一个非常长的场景名称用于测试芯片换行显示';
    final List<ProxyNode> nodes = <ProxyNode>[
      ProxyNode(
        id: '1',
        name: longName,
        protocol: ProxyProtocol.vless,
        server: 'very-long-hostname-for-exit-card-layout.example.com',
        port: 443,
        uuid: '00000000-0000-0000-0000-000000000001',
        region: 'HK',
      ),
      for (int i = 2; i <= 8; i++) _node('$i', '节点0$i', 'JP'),
    ];
    controller.recordLatencyOutcomes(
      <String, ({int? ms, String? error})>{
        for (int i = 1; i <= 8; i++) '$i': (ms: i * 10, error: null),
      },
      source: 'urltest',
    );
    controller.setHomeCards(<String>[HomeCards.exit, HomeCards.otherRoutes]);
    controller.setHomeExitCollapsed(false);
    controller.setHomeOtherRoutesCollapsed(false); // 本测试看其他路线卡，显式展开（默认折叠）
    engine.applyProfile(
      engine.profile.copyWith(
        name: longScene,
        pools: <ExitPool>[
          for (final ExitPool pool in engine.profile.pools)
            pool.id == 'pool-proxy' ? pool.copyWith(name: longPool) : pool,
        ],
      ),
    );
    // Seed engine nodes last (controller writes sync from the
    // empty data layer in this harness).
    engine.setNodes(nodes);

    // 360 logical width: the narrow-phone case that used to
    // truncate the name / source / server and clip long chips.
    tester.view.physicalSize = const Size(720, 2400);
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
                  sourceName: longSource,
                  latency: controller.latencyOf(node.id),
                ),
            ],
            selectedExit: exitNodeOf(
              nodes.first,
              sourceName: longSource,
              latency: controller.latencyOf(nodes.first.id),
            ),
            onToggleConnection: () async {},
            onExitSelected: (ExitNode exit) {
              engine.setPoolSelector(
                'pool-proxy',
                selectorType: SelectorType.manual,
                selectedNodeId: exit.id,
              );
            },
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);

    // 滚动卡口径：展开全显所有行且长行换行全文显示，
    // 长当前节点名在滚动屏当前行里完整可见；
    // source / server / scene chips are gone and the pool
    // name titles the card (title wraps in full below).
    final Finder nameFinder =
        find.textContaining('当前  香港超长节点名称用于测试窄屏两行显示完整内容', findRichText: true);
    expect(nameFinder, findsOneWidget);
    expect(tester.widget<RichText>(nameFinder).maxLines, isNull);
    expect(tester.widget<RichText>(nameFinder).overflow, TextOverflow.visible);
    expect(find.textContaining(longSource), findsNothing);
    expect(find.text('搜索池内节点'), findsNothing);
    expect(find.text('节点08'), findsNothing);
    expect(
      find.textContaining('very-long-hostname-for-exit-card-layout'),
      findsNothing,
    );
    expect(find.textContaining('当前延迟 10 ms'), findsOneWidget);
    expect(find.textContaining(longPool), findsWidgets);
    expect(find.textContaining(longScene), findsNothing);
    expect(tester.takeException(), isNull);

    // A latency update still reaches the memoized exit card.
    controller.recordLatencyOutcomes(
      <String, ({int? ms, String? error})>{
        '2': (ms: 5, error: null),
      },
      source: 'urltest',
    );
    engine.setNodes(nodes);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('当前延迟 5 ms'), findsOneWidget);
    expect(find.text('最快节点'), findsNothing);

    // Manual mode still lists no members and has no panel
    // search; the edit-entry note points at 编辑出口池.
    engine.setPoolSelector('pool-proxy',
        selectorType: SelectorType.manual, selectedNodeId: '1');
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('搜索池内节点'), findsNothing);
    expect(find.text('节点08'), findsNothing);
    expect(find.textContaining('实际走向：本机 →'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'exit card: other pools are mini-cards, rule-pinned node shows '
      'and re-picks without touching the pool', (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    const String longNode = '🇺🇸 美国超长指定节点名称用于测试规则行两行省略不溢出 ✨✨✨ 专线';
    final List<ProxyNode> nodes = <ProxyNode>[
      _node('1', '香港 01', 'HK'),
      _node('2', '日本 01', 'JP'),
      _node('3', longNode, 'US'),
    ];
    // Nodes live in the app data layer (as in the real app):
    // a kernel group report writes latencies back through the
    // app controller, whose notify syncs engine nodes from
    // visibleNodes — engine-only nodes would be wiped there.
    controller.state.manualNodes.addAll(nodes);
    controller.recordLatencyOutcomes(
      <String, ({int? ms, String? error})>{
        '1': (ms: 90, error: null),
        '2': (ms: 60, error: null),
        '3': (ms: 180, error: null),
      },
      source: 'urltest',
    );
    controller.setHomeCards(<String>[HomeCards.exit, HomeCards.otherRoutes]);
    controller.setHomeExitCollapsed(false);
    controller.setHomeOtherRoutesCollapsed(false); // 本测试看其他路线卡，显式展开（默认折叠）
    FlowPolicy policy(
      String id,
      String name, {
      String poolId = 'pool-proxy',
      SelectorType selector = SelectorType.auto,
      String? selected,
      bool enabled = true,
    }) =>
        FlowPolicy(
          id: id,
          name: name,
          flowClass: FlowClass(id: 'class-$id', name: name),
          poolId: poolId,
          selectorType: selector,
          selectedNodeId: selected,
          enabled: enabled,
        );
    engine.applyProfile(
      engine.profile.copyWith(
        finalPoolId: 'pool-proxy',
        finalDirect: false,
        pools: <ExitPool>[
          ExitPool(id: 'pool-proxy', name: '兜底池', includeAll: true),
          ExitPool(id: 'pool-stream', name: '流媒体池', includeAll: true),
          ExitPool(id: 'pool-idle', name: '闲置池', includeAll: true),
          // Rule-exclusive pool: showOnHome defaults on, so
          // it shows in 首页其他路线 like every other pool.
          ExitPool(
            id: 'pool-auto-gen',
            name: '我的规则·智能选择',
            includeAll: true,
            generatedByRule: true,
            originRuleId: 'rule-auto-gen',
          ),
        ],
        policies: <FlowPolicy>[
          policy('rule-1', '我的自定义规则',
              selector: SelectorType.manual, selected: '3'),
          policy('rule-stream', '流媒体', poolId: 'pool-stream'),
          policy('rule-auto-gen', '自动生成规则', poolId: 'pool-auto-gen'),
          // Disabled pin and a stale pick on an auto rule are
          // ignored by the compiler, so neither shows a row.
          policy('rule-off', '已停用规则',
              selector: SelectorType.manual, selected: '1', enabled: false),
          policy('rule-stale', '自动规则残留指定', selected: '1'),
        ],
      ),
    );
    // Seed engine nodes last (controller writes sync from the
    // empty data layer in this harness).
    engine.setNodes(nodes);
    // Probe timing cites the node+URL ledger, not the latency
    // store: seed it through the real entry — a kernel urltest
    // group report for the rule's dedicated clone （流媒体）,
    // stamped now, full coverage. The original 流媒体池 is
    // unreferenced residue and no longer compiles/probes.
    final int nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    engine.debugIngestKernelEvent(KernelGroupsEvent(<KernelGroup>[
      KernelGroup(
        tag: '流媒体',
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
          KernelGroupItem(
            tag: longNode,
            type: 'vless',
            urlTestDelayMs: 180,
            urlTestTimeSec: nowSec,
          ),
        ],
      ),
    ]));

    tester.view.physicalSize = const Size(720, 6400);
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

    Finder inRow(String key, Finder matching) => find.descendant(
          of: find.byKey(ValueKey<String>(key)),
          matching: matching,
        );

    // 其他路线按 showOnHome 多池展示（默认全开）：模板池、
    // 闲置池、规则专属池与规则克隆出的专属池有几个展示几个，
    // 不再折叠闲置池、也不再藏专属池。
    expect(find.text('其他路线'), findsOneWidget);
    expect(find.textContaining('闲置路线'), findsNothing);
    for (final String poolId in <String>[
      'pool-stream',
      'pool-idle',
      'pool-auto-gen',
      'pool-rule-rule-stream',
    ]) {
      expect(find.byKey(ValueKey<String>('exit-route-pool-$poolId')),
          findsOneWidget,
          reason: poolId);
    }

    // Rule-pinned exit: rule name · pinned node · latency ·
    // 规则指定， long node name wraps in full.
    expect(
        inRow('exit-route-rule-rule-1', find.text('我的自定义规则')), findsOneWidget);
    expect(inRow('exit-route-rule-rule-1', find.text('规则指定')), findsOneWidget);
    // 首页直连/规则指定自绘行与模板同口径：属性
    // 芯片左边缘对齐卡内容左边缘（标题左移 44），
    // 一行标题时顶边在身份块 32 下方 6dp。
    final Rect ruleTitle =
        tester.getRect(inRow('exit-route-rule-rule-1', find.text('我的自定义规则')));
    final Rect ruleBadge = tester.getRect(find.ancestor(
      of: inRow('exit-route-rule-rule-1', find.text('规则指定')),
      matching: find.byType(TagChip),
    ));
    expect(ruleBadge.left, closeTo(ruleTitle.left - 44, 1));
    expect(ruleBadge.top - ruleTitle.top, closeTo(32 + 6, 1));
    final Finder pinnedName =
        inRow('exit-route-rule-rule-1', find.text(longNode));
    expect(pinnedName, findsOneWidget);
    expect(tester.widget<Text>(pinnedName).maxLines, isNull);
    expect(tester.widget<Text>(pinnedName).overflow, TextOverflow.visible);
    expect(
        inRow('exit-route-rule-rule-1', find.text('180 ms')), findsOneWidget);
    expect(
      inRow('exit-route-rule-rule-1', find.textContaining('经「兜底池」')),
      findsOneWidget,
    );
    expect(find.text('已停用规则'), findsNothing);
    // The rule-exclusive pool shows (named after its rule).
    expect(inRow('exit-route-pool-pool-auto-gen', find.text('自动生成规则')),
        findsOneWidget);
    // The stale-pick auto rule shows as its dedicated pool
    // card (showOnHome default), never as a rule-pinned row.
    expect(
        find.byKey(
            const ValueKey<String>('exit-route-pool-pool-rule-rule-stale')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('exit-route-rule-rule-stale')),
        findsNothing);
    expect(tester.takeException(), isNull);

    // Pool card: name, mode badge, 本池当前 node, latency,
    // member/health and probe timing.
    expect(inRow('exit-route-pool-pool-stream', find.text('流媒体池')),
        findsOneWidget);
    expect(
        inRow('exit-route-pool-pool-stream', find.text('自动')), findsOneWidget);
    // 折叠露 2 行：当前 + 成员（富文本行）。
    expect(
        inRow('exit-route-pool-pool-stream',
            find.textContaining('当前  日本 01', findRichText: true)),
        findsOneWidget);
    // 当前延迟 lives in the expanded 信息 section (proxy
    // caliber), not the folded summary.
    expect(inRow('exit-route-pool-pool-stream', find.textContaining('当前延迟')),
        findsNothing);
    // 成员 summary is the count only; 健康 is expanded detail.
    expect(
      inRow('exit-route-pool-pool-stream',
          find.textContaining('成员', findRichText: true)),
      findsOneWidget,
    );
    expect(
      inRow('exit-route-pool-pool-stream',
          find.textContaining('健康', findRichText: true)),
      findsNothing,
    );
    // The rule cloned its own dedicated pool, so the original
    // shared pool is stock residue: 未被使用 badge + 不测速,
    // while the dedicated clone keeps the probe timing.
    expect(
      inRow('exit-route-pool-pool-stream', find.text('未被使用')),
      findsOneWidget,
    );
    // 状态只说一次：未被使用只在属性徽标，测速行只说
    // 不测速。队列当前→成员→健康→测速→最近变化，
    // 测速行第四行，两轮轮换后露。
    expect(
      inRow('exit-route-pool-pool-stream', find.textContaining('未被使用 · 不测速')),
      findsNothing,
    );
    for (int i = 0; i < 2; i++) {
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 600));
    }
    expect(
      inRow('exit-route-pool-pool-stream',
          find.textContaining('测速  不测速', findRichText: true)),
      findsOneWidget,
    );
    expect(
      inRow('exit-route-pool-pool-rule-rule-stream',
          find.textContaining('已测', findRichText: true)),
      findsOneWidget,
    );

    // Expanded other-routes has no outer card shell （不要卡
    // 中卡套层）: pool cards are the proxy-page template at
    // the same full width as the default-exit card, and
    // rule-pinned rows match that width.
    final double cardWidth = tester
        .getSize(find.byKey(const ValueKey<String>('home-exit-card')))
        .width;
    expect(
        tester
            .getSize(
                find.byKey(const ValueKey<String>('home-other-routes-card')))
            .width,
        cardWidth);
    final double routeWidth = tester
        .getSize(
            find.byKey(const ValueKey<String>('exit-route-pool-pool-stream')))
        .width;
    expect(routeWidth, cardWidth);
    expect(
        tester
            .getSize(
                find.byKey(const ValueKey<String>('exit-route-rule-rule-1')))
            .width,
        routeWidth);
    // Route pool cards are standard cards: 展开 text on the
    // title row (palette renders with the card-style provider
    // in the real app, same slot as the proxy page) and the
    // bottom 编辑 / 测速 actions.
    expect(
        find.descendant(
            of: find
                .byKey(const ValueKey<String>('exit-route-pool-pool-stream')),
            matching: find.text('编辑')),
        findsOneWidget);
    expect(
        find.descendant(
            of: find
                .byKey(const ValueKey<String>('exit-route-pool-pool-stream')),
            matching: find.text('展开')),
        findsOneWidget);

    // Tap the rule row: node picker scoped to the rule; picking
    // rewrites only this rule, never the pool selector.
    await tester.ensureVisible(
        find.byKey(const ValueKey<String>('exit-route-rule-rule-1')));
    await tester
        .tap(find.byKey(const ValueKey<String>('exit-route-rule-rule-1')));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('规则指定节点：与「代理」页同一出口池面板，只看信息'),
      findsOneWidget,
    );
    // Standard pool panel in the sheet: mode segments, edit
    // capsule and current-node banner; no member list.
    expect(find.text('故障转移'), findsWidgets);
    // Sheet capsule + the pool cards' bottom 编辑 behind it.
    expect(find.text('编辑'), findsWidgets);
    expect(find.text('本池当前节点'), findsOneWidget);
    expect(find.text('搜索池内节点'), findsNothing);

    // Re-pick 香港 01 through 编辑出口池: manual current
    // pick there is the direct pin for this rule.
    await tester.ensureVisible(find.text('编辑').last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('编辑').last);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.ensureVisible(find.text('香港 01').last);
    await tester.pump(const Duration(milliseconds: 300));
    // 点击统一口径：点卡只切换勾选，设当前点下区按钮。
    final Finder setCurrent =
        find.byKey(const ValueKey<String>('node-template-set-current-1'));
    await tester.ensureVisible(setCurrent);
    await tester.pumpAndSettle();
    await tester.tap(setCurrent);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('当前选中：香港 01'), findsOneWidget);
    await tester.ensureVisible(find.text('保存').last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('保存').last);
    await tester.pump(const Duration(milliseconds: 600));
    final FlowPolicy rule =
        engine.profile.policies.firstWhere((FlowPolicy p) => p.id == 'rule-1');
    expect(rule.selectedNodeId, '1');
    expect(rule.selectorType, SelectorType.manual);
    final ExitPool proxy =
        engine.profile.pools.firstWhere((ExitPool p) => p.id == 'pool-proxy');
    expect(proxy.selectorType, SelectorType.auto);
    expect(proxy.selectedNodeId, isNull);
    expect(inRow('exit-route-rule-rule-1', find.text('香港 01')), findsOneWidget);
    expect(inRow('exit-route-rule-rule-1', find.text('90 ms')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'default exit: 设为默认出口 moves finalPoolId and the home card; '
      'showOnHome off hides a pool; exclusive pool cannot be default',
      (WidgetTester tester) async {
    final AppController controller = AppController();
    final EngineController engine = EngineController(app: controller);
    final List<ProxyNode> nodes = <ProxyNode>[
      _node('1', '香港 01', 'HK'),
      _node('2', '日本 01', 'JP'),
    ];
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
    engine.applyProfile(
      engine.profile.copyWith(
        finalPoolId: 'pool-proxy',
        finalDirect: false,
        pools: <ExitPool>[
          ExitPool(id: 'pool-proxy', name: '兜底池', includeAll: true),
          ExitPool(id: 'pool-stream', name: '流媒体池', includeAll: true),
          ExitPool(
            id: 'pool-hidden',
            name: '隐藏池',
            includeAll: true,
            showOnHome: false,
          ),
          ExitPool(
            id: 'pool-excl',
            name: '规则专属池甲',
            includeAll: true,
            generatedByRule: true,
            originRuleId: 'rule-excl',
          ),
        ],
        // Preset template that left the live list (clone
        // source only): never shows on home, showOnHome or not.
        preservedBuiltinPools: <String, ExitPool>{
          'pool-ai': ExitPool(id: 'pool-ai', name: 'AI池', includeAll: true),
        },
        policies: <FlowPolicy>[
          FlowPolicy(
            id: 'rule-excl',
            name: '专属规则',
            flowClass: FlowClass(id: 'class-excl', name: '专属规则'),
            poolId: 'pool-excl',
          ),
        ],
      ),
    );
    engine.setNodes(nodes);

    tester.view.physicalSize = const Size(720, 6400);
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

    // Default exit card heads with the default pool's name;
    // other routes show every showOnHome pool (exclusive
    // included) and never the switched-off one.
    expect(find.text('默认出口'), findsOneWidget);
    // Pool name titles the default card itself.
    expect(
        find.descendant(
          of: find
              .byKey(const ValueKey<String>('exit-default-pool-pool-proxy')),
          matching: find.text('兜底池'),
        ),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('exit-route-pool-pool-stream')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('exit-route-pool-pool-excl')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('exit-route-pool-pool-hidden')),
        findsNothing);
    expect(find.text('隐藏池'), findsNothing);
    expect(find.byKey(const ValueKey<String>('exit-route-pool-pool-ai')),
        findsNothing);
    expect(find.text('AI池'), findsNothing);
    // Live manual pool and exclusive pool display together;
    // the scope badge distinguishes them.
    expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('exit-route-pool-pool-stream')),
          matching: find.textContaining('共用 ·'),
        ),
        findsOneWidget);
    expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('exit-route-pool-pool-excl')),
          matching: find.text('专属'),
        ),
        findsOneWidget);

    // Exclusive pool: no 设为默认出口 button, explicit reason.
    // (Dedicated pools are named after their rule: 专属规则.)
    final Finder exclHeader = find.descendant(
      of: find.byKey(const ValueKey<String>('exit-route-pool-pool-excl')),
      matching: find.text('专属规则'),
    );
    await tester.ensureVisible(exclHeader);
    await tester.tap(exclHeader);
    await tester.pump(const Duration(milliseconds: 400));
    // No 设为默认出口 on the exclusive card itself (other
    // pools' bottom bars legitimately carry it folded).
    expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('exit-route-pool-pool-excl')),
          matching: find.text('设为默认出口'),
        ),
        findsNothing);
    expect(find.textContaining('专属出口不能设默认出口'), findsOneWidget);
    await tester.tap(exclHeader);
    await tester.pump(const Duration(milliseconds: 400));

    // Non-default pool edit says the default exit is untouched.
    await tester.ensureVisible(find.text('流媒体池'));
    await tester.tap(find.text('流媒体池'));
    await tester.pump(const Duration(milliseconds: 400));
    final Finder panel =
        find.byKey(const ValueKey<String>('pool-panel-pool-stream'));
    expect(panel, findsOneWidget);
    await tester
        .ensureVisible(find.descendant(of: panel, matching: find.text('手动')));
    await tester.tap(find.descendant(of: panel, matching: find.text('手动')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(engine.profile.finalPoolId, 'pool-proxy');

    // 设为默认出口 lives in the card bottom bar (not repeated
    // in the panel): finalPoolId moves, home card re-heads
    // with the new default pool, the old default joins 其他路线.
    expect(find.descendant(of: panel, matching: find.text('设为默认出口')),
        findsNothing);
    final Finder setDefault = find.descendant(
      of: find.byKey(const ValueKey<String>('exit-route-pool-pool-stream')),
      matching: find.text('设为默认出口'),
    );
    await tester.ensureVisible(setDefault);
    await tester.tap(setDefault);
    await tester.pump(const Duration(milliseconds: 400));
    expect(engine.profile.finalPoolId, 'pool-stream');
    expect(engine.profile.finalDirect, isFalse);
    expect(find.textContaining('已设为默认出口：「流媒体池」池'), findsOneWidget);
    // The new default pool now titles the default card, with
    // its role in the meta line; it leaves 其他路线.
    expect(
        find.descendant(
          of: find
              .byKey(const ValueKey<String>('exit-default-pool-pool-stream')),
          matching: find.text('流媒体池'),
        ),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('exit-route-pool-pool-stream')),
        findsNothing);
    expect(find.byKey(const ValueKey<String>('exit-route-pool-pool-proxy')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('exit-route-pool-pool-hidden')),
        findsNothing);
    expect(tester.takeException(), isNull);
  });
}
