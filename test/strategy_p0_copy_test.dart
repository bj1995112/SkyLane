/// Strategy / English P0 copy batch:
/// - Tailscale endpoints are never labelled as xhttp, and the
///   audited tr() keys have English entries;
/// - visible terminology is 出口池/池内/测速本池, with 定位已选
///   (designated pick) vs 定位当前 (pool current) kept by scope;
/// - new-rule placement hides 国内直连之前/之后 when there is no
///   CN-direct policy and never lands behind the catch-all;
/// - the overview fallback follows finalDirect / REJECT / pool;
/// - rule-set source switching states its consequences and the
///   recommendation wording is neutral.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/app/l10n.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/ui/mock_data.dart';
import 'package:skylane/ui/pages/strategy_page.dart';
import 'package:skylane/ui/widgets/node_picker.dart';

ProxyNode _proxyNode(String id) => ProxyNode(
      id: id,
      name: id.toUpperCase(),
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: '00000000-0000-4000-8000-000000000001',
      region: 'HK',
    );

ExitNode _exitNode({
  required String id,
  required String protocol,
  bool unsupported = false,
}) =>
    ExitNode(
      id: id,
      name: id,
      regionCode: 'HK',
      regionName: '中国香港',
      city: '',
      protocol: protocol,
      latencyMs: 0,
      jitterMs: 0,
      lossPercent: 0,
      score: 0,
      loadPercent: 0,
      uptimePercent: 0,
      downloadMbps: 0,
      uploadMbps: 0,
      exitIp: '',
      sourceName: '手动添加',
      isUnsupported: unsupported,
      latencyLabel: unsupported ? '不支持' : '未测速',
    );

RoutingProfile _profile({
  bool finalDirect = false,
  List<ExitPool> pools = const <ExitPool>[],
  String? finalPoolId,
}) =>
    RoutingProfile(
      id: 'p1',
      name: '测试场景',
      pools: pools,
      finalPoolId: finalPoolId,
      finalDirect: finalDirect,
    );

void main() {
  setUpAll(() {
    const MethodChannel methods = MethodChannel('com.skylane.app/kernel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (MethodCall call) async => null);
    const MethodChannel events = MethodChannel('com.skylane.app/kernel_events');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, (MethodCall call) async => null);
  });

  group('English dictionary P0 keys', () {
    const SkyL10n en = SkyL10n(language: 'en', child: SizedBox.shrink());

    test('audited missing keys now translate', () {
      expect(en.tr('刷新网络信息'), 'Refresh network info');
      expect(en.tr('xhttp 不支持'), 'xhttp unsupported');
      expect(
        en.tr('xhttp 传输 · 内核不支持 · 已排除出出口池'),
        contains('xhttp transport'),
      );
      expect(en.tr('已指定'), 'Designated');
      expect(en.tr('Tailscale 不支持'), 'Tailscale unsupported');
      expect(
        en.tr('Tailscale 端点 · 内核未包含该组件 · 已排除出出口池'),
        contains('Tailscale endpoint'),
      );
    });

    test('restore-recommended and pool terminology', () {
      expect(en.tr('恢复推荐'), 'Restore recommended settings');
      expect(en.tr('池内排序'), 'Sort pool members');
      expect(en.tr('搜索池内节点'), 'Search nodes in pool');
      expect(en.tr('测速本池'), 'Test this pool');
      expect(en.tr('末尾（兜底之前）'), 'At the end (before fallback)');
      expect(en.tr('★ 推荐'), '★ Recommended');
    });
  });

  group('unsupported node wording', () {
    test('chip/detail labels split Tailscale from xhttp', () {
      final ExitNode ts =
          _exitNode(id: 'ts', protocol: 'Tailscale', unsupported: true);
      final ExitNode xh =
          _exitNode(id: 'xh', protocol: 'VLESS', unsupported: true);
      expect(unsupportedNodeChipLabel(ts), 'Tailscale 不支持');
      expect(unsupportedNodeDetailLabel(ts), contains('Tailscale 端点'));
      expect(unsupportedNodeDetailLabel(ts), isNot(contains('xhttp')));
      expect(unsupportedNodeChipLabel(xh), 'xhttp 不支持');
      expect(unsupportedNodeDetailLabel(xh), contains('xhttp 传输'));
    });

    testWidgets('Tailscale row renders Tailscale copy, tap explains it',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: SkyL10n(
            language: 'en',
            child: Scaffold(
              body: NodePickerRow(
                node: _exitNode(
                    id: 'ts-node', protocol: 'Tailscale', unsupported: true),
                selected: false,
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Tailscale unsupported'), findsOneWidget);
      expect(find.textContaining('Tailscale endpoint'), findsOneWidget);
      expect(find.textContaining('xhttp'), findsNothing);

      await tester.tap(find.text('ts-node'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('Tailscale endpoint'), findsWidgets);
      expect(find.textContaining('xhttp'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('locate labels keep scope, hint explains it',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: NodePickerList(
              nodes: <ExitNode>[_exitNode(id: 'hk1', protocol: 'VLESS')],
              selectedId: 'hk1',
              onSelected: (_) {},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('定位已选'), findsOneWidget);
      expect(find.text('定位当前'), findsNothing);
      final Tooltip tooltip = tester.widget<Tooltip>(
        find.ancestor(
          of: find.text('定位已选'),
          matching: find.byType(Tooltip),
        ),
      );
      expect(tooltip.message, '在本列表里找到已指定的节点');
    });
  });

  group('overview fallback label', () {
    final ProxyNode node = _proxyNode('n1');

    test('finalDirect, reject pin, direct pin, proxy pool', () {
      expect(strategyFallbackLabels(_profile(finalDirect: true)).$1, '直连');
      expect(
        strategyFallbackLabels(
            _profile(
              pools: <ExitPool>[
                ExitPool(
                  id: 'pool',
                  name: 'Proxy',
                  nodeIds: <String>['n1'],
                  selectorType: SelectorType.manual,
                  selectedNodeId: kRejectMemberId,
                  includeReject: true,
                ),
              ],
              finalPoolId: 'pool',
            ),
            nodes: <ProxyNode>[node]).$1,
        '拦截 · Proxy',
      );
      expect(
        strategyFallbackLabels(_profile(
          pools: <ExitPool>[
            ExitPool(
              id: 'pool',
              name: 'Proxy',
              selectorType: SelectorType.manual,
              selectedNodeId: kDirectMemberId,
              includeDirect: true,
            ),
          ],
          finalPoolId: 'pool',
        )).$1,
        '直连 · Proxy',
      );
      expect(
        strategyFallbackLabels(
            _profile(
              pools: <ExitPool>[
                ExitPool(id: 'pool', name: 'Proxy', nodeIds: <String>['n1']),
              ],
              finalPoolId: 'pool',
            ),
            nodes: <ProxyNode>[node]).$1,
        '代理池 · Proxy',
      );
    });

    test('no pool / empty pool reject instead of blanket proxy', () {
      expect(strategyFallbackLabels(_profile()).$1, contains('拦截'));
      expect(
        strategyFallbackLabels(
            _profile(
              pools: <ExitPool>[ExitPool(id: 'pool', name: 'Proxy')],
              finalPoolId: 'pool',
            ),
            nodes: <ProxyNode>[node]).$1,
        contains('拦截 · Proxy'),
      );
      // A stale direct pin (DIRECT member removed) rejects too.
      expect(
        strategyFallbackLabels(
            _profile(
              pools: <ExitPool>[
                ExitPool(
                  id: 'pool',
                  name: 'Proxy',
                  nodeIds: <String>['n1'],
                  selectorType: SelectorType.manual,
                  selectedNodeId: kDirectMemberId,
                ),
              ],
              finalPoolId: 'pool',
            ),
            nodes: <ProxyNode>[node]).$1,
        contains('拦截'),
      );
    });
  });

  testWidgets('overview shows reject fallback, not proxy',
      (WidgetTester tester) async {
    final AppController app = AppController();
    app.state.manualNodes.add(_proxyNode('n1'));
    app.state.activeProfile = RoutingProfile(
      id: 'p1',
      name: '测试场景',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-main',
          name: 'Proxy',
          nodeIds: <String>['n1'],
          selectorType: SelectorType.manual,
          selectedNodeId: kRejectMemberId,
          includeReject: true,
        ),
      ],
      policies: <FlowPolicy>[
        FlowPolicy(
          id: 'pol-final',
          name: '兜底',
          flowClass: FlowClass(id: 'cls-final', name: '全部'),
          poolId: 'pool-main',
        ),
      ],
      finalPoolId: 'pool-main',
    );
    final EngineController engine = EngineController(app: app);
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(body: StrategyPage(engine: engine, controller: app)),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    // Folded scene strip summary names the reject fallback;
    // expanding shows the exact fallback stat + label.
    expect(find.textContaining('兜底拦截 · Proxy'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey<String>('strategy-scene-fold')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('拦截 · Proxy'), findsWidgets);
    expect(find.text('兜底去向'), findsOneWidget);
  });

  testWidgets(
      'new rule without CN-direct hides before/after, '
      'lands before the catch-all', (WidgetTester tester) async {
    final AppController app = AppController();
    app.state.manualNodes.add(_proxyNode('n1'));
    app.state.activeProfile = RoutingProfile(
      id: 'p1',
      name: '测试场景',
      pools: <ExitPool>[
        ExitPool(id: 'pool-main', name: 'Proxy', nodeIds: <String>['n1']),
      ],
      policies: <FlowPolicy>[
        FlowPolicy(
          id: 'pol-final',
          name: '兜底',
          flowClass: FlowClass(id: 'cls-final', name: '全部'),
          poolId: 'pool-main',
        ),
      ],
      finalPoolId: 'pool-main',
    );
    final EngineController engine = EngineController(app: app);
    tester.view.physicalSize = const Size(780, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(body: StrategyPage(engine: engine, controller: app)),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    for (int i = 0; i < 10 && find.text('新建').evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -600));
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.ensureVisible(find.text('新建'));
    await tester.tap(find.text('新建'));
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('新建规则'), findsOneWidget);
    expect(find.text('国内直连之前'), findsNothing);
    expect(find.text('国内直连之后'), findsNothing);
    expect(find.text('规则表最前'), findsOneWidget);
    expect(find.text('末尾（兜底之前）'), findsOneWidget);
    expect(find.textContaining('当前没有「国内直连」策略'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, '例如 游戏平台'), '我的规则');
    await tester.enterText(
        find.widgetWithText(TextField, 'example.com'), 'mysite.example.com');
    await tester.ensureVisible(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 600));

    final List<FlowPolicy> policies = engine.profile.policies;
    final FlowPolicy created =
        policies.firstWhere((FlowPolicy p) => p.name == '我的规则');
    // Before the trailing catch-all, never behind it.
    expect(policies.indexOf(created), policies.length - 2);
    expect(policies.last.id, 'pol-final');
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('rule-set source card states switch consequences',
      (WidgetTester tester) async {
    final AppController app = AppController();
    final EngineController engine = EngineController(app: app);
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: StrategyPage(
          engine: engine,
          controller: app,
          initialSubPage: '规则集',
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    for (int i = 0;
        i < 12 && find.textContaining('切换后果').evaluate().isEmpty;
        i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -600));
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.textContaining('新来源下属规则集会全部启用'), findsOneWidget);
    expect(find.textContaining('旧来源的本地缓存不会迁移到新来源'), findsOneWidget);
    expect(find.textContaining('下载失败也不会自动切回旧来源'), findsOneWidget);
    expect(find.textContaining('官方最稳'), findsNothing);
    expect(find.textContaining('第一推荐'), findsNothing);
    expect(find.textContaining('第二推荐'), findsNothing);
    expect(find.text('★ 推荐'), findsOneWidget);
  });
}
