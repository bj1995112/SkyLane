// High-severity batch regressions:
//  - DNS 追踪 system resolver is a direct baseline (app never in TUN)
//    [covered in dns_trace_test]
//  - 解锁检测 with the mixed port closed must not claim the
//    current proxy exit
//  - 诊断导出 redacts credentials echoed into logs/errors
//  - 自动更新 picker preserves non-preset intervals instead of
//    silently turning auto-update off on save
//  - 节点上游/链候选 exclude nodes that cannot compile
//  - 分组当前 never invents a first-member phantom
//  - 测速全部 coverage/summary names uncovered members
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/app_theme.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/chain_hops.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/data/diagnostic_redaction.dart';
import 'package:skylane/data/node_view.dart';
import 'package:skylane/platform/kernel_channel.dart';
import 'package:skylane/ui/pages/subscriptions_page.dart';
import 'package:skylane/ui/widgets/diagnostics_panel.dart';
import 'package:skylane/ui/widgets/node_picker.dart';

ProxyNode _node(
  String id, {
  ProxyProtocol protocol = ProxyProtocol.vless,
  String? uuid = '00000000-0000-4000-8000-000000000001',
  String? password,
  String server = 'node.example.com',
  int port = 443,
  Map<String, dynamic>? options,
}) =>
    ProxyNode(
      id: id,
      name: id,
      protocol: protocol,
      server: server,
      port: port,
      uuid: uuid,
      password: password,
      options: options,
    );

void main() {
  group('chain candidates exclude uncompilable nodes', () {
    test('broken credentials / transport / endpoint never offered', () {
      final List<ProxyNode> nodes = <ProxyNode>[
        _node('good'),
        _node('bad-uuid', uuid: 'not-a-uuid'),
        _node('no-uuid', uuid: null),
        _node('bad-port', port: 0),
        _node('no-server', server: ''),
        _node('xhttp', options: <String, dynamic>{'transportType': 'xhttp'}),
        _node('odd-transport',
            options: <String, dynamic>{'transportType': 'kcp'}),
        _node('vless-enc',
            options: <String, dynamic>{'vlessEncryption': 'mlkem768'}),
        _node('shadowtls-no-host',
            protocol: ProxyProtocol.shadowsocks,
            password: 'pw',
            options: <String, dynamic>{'shadowTlsPassword': 'x'}),
        _node('ss-no-method',
            protocol: ProxyProtocol.shadowsocks, password: 'pw'),
        _node('wg',
            protocol: ProxyProtocol.wireguard,
            options: <String, dynamic>{
              'privateKey': 'k',
              'peerPublicKey': 'p',
            }),
      ];
      expect(
        chainNodeCandidates(nodes).map((ProxyNode n) => n.id),
        <String>['good'],
      );
    });

    test('duplicate id: broken first copy is not masked by good second', () {
      final List<ProxyNode> nodes = <ProxyNode>[
        _node('dup', uuid: 'broken'),
        _node('dup'),
        _node('other'),
      ];
      expect(
        chainNodeCandidates(nodes).map((ProxyNode n) => n.id),
        <String>['other'],
      );
    });

    test('pool of only broken members / broken manual pin is blocked', () {
      final ProxyNode broken = _node('broken', uuid: 'nope');
      final ProxyNode good = _node('good');
      ProxyNode? byId(String? id) => switch (id) {
            'broken' => broken,
            'good' => good,
            _ => null,
          };
      expect(
        chainPoolBlockReason(
          ExitPool(id: 'p1', name: '坏池', nodeIds: <String>['broken']),
          exitPoolId: null,
          members: <ProxyNode>[broken],
          nodeById: byId,
        ),
        contains('参数不完整'),
      );
      expect(
        chainPoolBlockReason(
          ExitPool(
            id: 'p2',
            name: '手动坏固定',
            nodeIds: <String>['broken', 'good'],
            selectorType: SelectorType.manual,
            selectedNodeId: 'broken',
          ),
          exitPoolId: null,
          members: <ProxyNode>[broken, good],
          nodeById: byId,
        ),
        contains('固定节点参数不完整'),
      );
      expect(
        chainPoolBlockReason(
          ExitPool(id: 'p3', name: '好池', nodeIds: <String>['broken', 'good']),
          exitPoolId: null,
          members: <ProxyNode>[broken, good],
          nodeById: byId,
        ),
        isNull,
      );
    });
  });

  group('diagnostic redaction', () {
    test('known secrets, URLs, key=value, bearer and UUIDs are hidden', () {
      const String subUrl = 'https://airport.example/sub?token=tok-123456';
      const String log = 'fetch $subUrl failed\n'
          'outbound server=node.example.com password=hunter2secret '
          'uuid=00000000-0000-4000-8000-000000000001\n'
          '"privateKey": "wg-private-key-value" Authorization: Bearer abcdefgh12345678\n'
          'ss://YWVzLTI1Ni1nY206cGFzc3dvcmQ@node.example.com:8388#HK\n'
          'lan password is lan-secret-99 and pool 默认池 ok 12 ms';
      final String out = redactDiagnosticText(
        log,
        knownSecrets: const <String?>[
          subUrl,
          'lan-secret-99',
          'node.example.com'
        ],
      );
      expect(out, isNot(contains('tok-123456')));
      expect(out, isNot(contains('hunter2secret')));
      expect(out, isNot(contains('00000000-0000-4000-8000-000000000001')));
      expect(out, isNot(contains('wg-private-key-value')));
      expect(out, isNot(contains('abcdefgh12345678')));
      expect(out, isNot(contains('YWVzLTI1Ni1nY206cGFzc3dvcmQ')));
      expect(out, isNot(contains('lan-secret-99')));
      expect(out, isNot(contains('node.example.com')));
      // Ordinary diagnostic content survives.
      expect(out, contains('默认池'));
      expect(out, contains('12 ms'));
      expect(out, contains('password='));
    });

    test('sensitive option values are collected recursively', () {
      final List<String> values = sensitiveOptionValues(<String, dynamic>{
        'privateKey': 'wg-key',
        'sni': 'example.com',
        'nested': <String, dynamic>{'shadowTlsPassword': 'st-pw'},
        'list': <dynamic>[
          <String, dynamic>{'obfsPassword': 'obfs-pw'},
        ],
      }).toList();
      expect(values, containsAll(<String>['wg-key', 'st-pw', 'obfs-pw']));
      expect(values, isNot(contains('example.com')));
    });
  });

  group('auto-update interval preservation', () {
    test('labels cover preset and non-preset intervals', () {
      expect(autoUpdateIntervalLabel(0), '关闭');
      expect(autoUpdateIntervalLabel(1), '每小时');
      expect(autoUpdateIntervalLabel(12), '每 12 小时');
      expect(autoUpdateIntervalLabel(24), '每天');
      expect(autoUpdateIntervalLabel(72), '每 72 小时');
      expect(autoUpdateIntervalLabel(168), '每周');
    });

    test('source carries hours, not only a label', () {
      final source = subscriptionSourceOf(
        Subscription(
          id: 's1',
          name: '机场',
          url: 'https://example.com/sub',
          updateIntervalHours: 12,
          nodes: const <ProxyNode>[],
        ),
        SubscriptionMeta(formatLabel: 'Clash YAML'),
      );
      expect(source.autoUpdateIntervalHours, 12);
      expect(source.autoUpdateLabel, '每 12 小时');
    });
  });

  group('speed-test summary coverage', () {
    test('uncovered members are named, denominator stays measured', () {
      final String message = poolProbeSummaryMessage(
        (
          total: 10,
          measured: 6,
          ok: 5,
          unsupported: 1,
          fastestMs: 42,
          fastestNodeId: 'n1',
          viaUrltest: true,
          viaTcp: false,
        ),
        poolName: '默认池',
        fastestName: '节点甲',
      );
      expect(message, contains('5/6 连通'));
      expect(message, contains('1 个 UDP 协议测不了'));
      expect(message, contains('3 个未覆盖'));
    });
  });

  group('widget regressions', () {
    setUpAll(() {
      const MethodChannel methods = MethodChannel('com.skylane.app/kernel');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methods, (MethodCall call) async => null);
      const MethodChannel events =
          MethodChannel('com.skylane.app/kernel_events');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(events, (MethodCall call) async => null);
    });

    testWidgets('unlock: connected but mixed port closed reads direct',
        (WidgetTester tester) async {
      final AppController controller = AppController();
      controller.state.activeProfile = RoutingProfile(
        id: 'p1',
        name: '测试',
        mixedPort: 0,
        pools: <ExitPool>[
          ExitPool(id: 'pool', name: '默认池', nodeIds: const <String>[]),
        ],
        finalPoolId: 'pool',
      );
      final EngineController engine = EngineController(app: controller);
      engine.debugIngestKernelEvent(
          const KernelStateEvent(KernelState.running, null));
      expect(engine.connected, isTrue);
      tester.view.physicalSize = const Size(780, 3200);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ListView(
              children: <Widget>[
                DiagnosticsPanel(
                  engine: engine,
                  controller: controller,
                  onlyTab: DiagnosticsTab.unlock,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('混合端口已关闭'), findsOneWidget);
      expect(find.textContaining('不代表代理出口'), findsOneWidget);
      expect(find.textContaining('经本地混合端口（当前出口）请求'), findsNothing);
      expect(tester.takeException(), isNull);
      engine.dispose();
    });

    testWidgets('group card: direct current is not a phantom first node',
        (WidgetTester tester) async {
      final AppController app = AppController();
      app.state.subscriptions.add(Subscription(
        id: 'sub1',
        name: '机场',
        url: 'https://example.com/sub?token=fake',
        nodes: <ProxyNode>[
          _node('n1').copyWith(name: '节点甲'),
          _node('n2').copyWith(name: '节点乙'),
        ],
      ));
      app.state.activeProfile = RoutingProfile(
        id: 'p1',
        name: '测试场景',
        pools: <ExitPool>[
          // Manual pool pinned to DIRECT with real members: the
          // card must read 当前 直连, never the first member.
          ExitPool(
            id: 'pool-direct',
            name: '直连池',
            nodeIds: <String>['n1', 'n2'],
            selectorType: SelectorType.manual,
            selectedNodeId: kDirectMemberId,
            includeDirect: true,
          ),
          // Auto pool with members but no measurement/kernel pick:
          // 当前 无, not a phantom first member.
          ExitPool(
            id: 'pool-auto',
            name: '自动池',
            nodeIds: <String>['n1', 'n2'],
          ),
        ],
        finalPoolId: 'pool-direct',
      );
      final EngineController engine = EngineController(app: app);
      tester.view.physicalSize = const Size(720, 1600);
      tester.view.devicePixelRatio = 2.0;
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
      await tester.tap(find.text('出口 · 2'));
      await tester.pump(const Duration(milliseconds: 300));
      // 滚动屏行是「标签  值」富文本（双空格分隔），
      // 当前永远第一行，折叠两行内直接可见。
      expect(find.textContaining('当前  直连'), findsOneWidget);
      expect(find.textContaining('当前  无'), findsOneWidget);
      expect(find.textContaining('当前  节点甲'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
