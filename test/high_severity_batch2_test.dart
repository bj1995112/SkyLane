/// High-severity batch 2: per-app empty wording, backup-restore
/// local secrets, QUIC system-rule wording, disabled rule-set
/// logic warnings, template preview actual diff, deleting a
/// custom rule-set leaving no catch-all, manual-fault wording,
/// home/notification exit label, insights destination exits.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/policy_diagnosis.dart';
import 'package:skylane/core/presets.dart';
import 'package:skylane/data/app_controller.dart';
import 'package:skylane/data/app_store.dart';
import 'package:skylane/platform/kernel_channel.dart';

ProxyNode _node(String id, String name) => ProxyNode(
      id: id,
      name: name,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
    );

RoutingProfile _profile({
  List<FlowPolicy> policies = const <FlowPolicy>[],
  List<ExitPool> pools = const <ExitPool>[],
  List<RuleSetRef> ruleSets = const <RuleSetRef>[],
  String? finalPoolId,
  bool finalDirect = false,
}) =>
    RoutingProfile(
      id: 'p-test',
      name: '测试',
      policies: policies,
      pools: pools,
      ruleSets: ruleSets,
      finalPoolId: finalPoolId,
      finalDirect: finalDirect,
    );

String _src(String path) => File(path).readAsStringSync();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('分应用未选文案与拒启逻辑一致', () {
    final String settings = _src('lib/ui/pages/settings_page.dart');
    expect(settings, contains('未选将拒绝启动'));
    expect(settings, isNot(contains('未选=全部）')));
    final List<CompileIssue> issues = validateCompileInputs(
      _profile(),
      const <ProxyNode>[],
      options: const CompileOptions(perAppMode: 'include'),
    );
    expect(
      issues.any(
          (CompileIssue i) => i.code == 'per_app_include_empty' && i.isError),
      isTrue,
    );
  });

  test('备份恢复保留本机密钥与 WebDAV 目标，外部值不覆盖', () {
    final AppController controller = AppController();
    // Fresh device: identifiers come back, secrets never do.
    controller.replaceState(StoredState(
      settings: AppSettings(
        webdavUrl: 'https://dav.example.com/',
        webdavUsername: 'local-user',
        webdavPassword: 'local-dav',
        clashApiSecret: 'local-clash',
        lanUsername: 'local-lan',
        lanPassword: 'local-lan-pass',
      ),
    ));
    expect(controller.settings.webdavUrl, 'https://dav.example.com/');
    expect(controller.settings.webdavUsername, 'local-user');
    expect(controller.settings.lanUsername, 'local-lan');
    expect(controller.settings.webdavPassword, isEmpty);
    expect(controller.settings.clashApiSecret, isEmpty);
    expect(controller.settings.lanPassword, isEmpty);
    // User re-enters secrets on this device.
    controller.settings
      ..webdavPassword = 'local-dav'
      ..clashApiSecret = 'local-clash'
      ..lanPassword = 'local-lan-pass';
    controller.replaceState(StoredState(
      settings: AppSettings(
        webdavUrl: 'https://evil.example.com/',
        webdavUsername: 'evil',
        webdavPassword: 'evil-dav',
        clashApiSecret: 'evil-clash',
        lanUsername: 'evil-lan',
        lanPassword: 'evil-lan-pass',
      ),
    ));
    final AppSettings s = controller.settings;
    expect(s.webdavUrl, 'https://dav.example.com/');
    expect(s.webdavUsername, 'local-user');
    expect(s.webdavPassword, 'local-dav');
    expect(s.clashApiSecret, 'local-clash');
    expect(s.lanUsername, 'local-lan');
    expect(s.lanPassword, 'local-lan-pass');
    controller.replaceState(StoredState(settings: AppSettings()));
    expect(controller.settings.clashApiSecret, 'local-clash');
    expect(controller.settings.lanPassword, 'local-lan-pass');
  });

  test('QUIC 系统规则文案不承诺境外/国内游戏豁免', () {
    final String strategy = _src('lib/ui/pages/strategy_page.dart');
    final String settings = _src('lib/ui/pages/settings_page.dart');
    expect(strategy, contains('未被国内集命中的国内/游戏 QUIC 也会被拒绝'));
    expect(strategy, isNot(contains('国内与游戏流量不受影响')));
    expect(settings, isNot(contains('拒绝境外 QUIC')));
    final PolicyDiagnosis d = PolicyDiagnosis(
      policy: FlowPolicy(
        id: 'pol-x',
        name: 'X',
        flowClass: FlowClass(id: 'cls-x', name: 'X'),
      ),
      kind: PolicyDiagnosisKind.zero,
      outboundLabel: 'Proxy',
      connections: 0,
      uplinkBytes: 0,
      downlinkBytes: 0,
      sharedWith: const <String>[],
      earlierPolicies: 0,
      blockQuic: true,
    );
    expect(d.reason, contains('广告/私有/国内直连之后'));
    expect(d.reason, isNot(contains('在分类策略前被拒绝')));
  });

  test('关闭规则集逻辑警告：唯一条件停用、全部命中/取反扩大', () {
    RoutingProfile withClass(FlowClass c) => _profile(
          policies: <FlowPolicy>[
            FlowPolicy(id: 'pol-x', name: 'X', flowClass: c),
          ],
          ruleSets: <RuleSetRef>[
            RuleSetRef(
              tag: 'custom-x',
              url: 'https://example.com/x.srs',
              enabled: false,
              sourceId: 'custom-single',
            ),
          ],
        );
    List<CompileIssue> issuesFor(FlowClass c) =>
        validateCompileInputs(withClass(c), const <ProxyNode>[]);

    final List<CompileIssue> sole = issuesFor(FlowClass(
      id: 'cls-x',
      name: 'X',
      ruleSetTags: const <String>['custom-x'],
    ));
    expect(
      sole.any((CompileIssue i) =>
          i.code == 'policy_ruleset_missing' &&
          i.message.contains('唯一条件已失效') &&
          i.message.contains('不会变成全匹配')),
      isTrue,
      reason: sole.map((CompileIssue i) => i.message).join('\n'),
    );

    final List<CompileIssue> and = issuesFor(FlowClass(
      id: 'cls-x',
      name: 'X',
      domainSuffixes: const <String>['example.com'],
      ruleSetTags: const <String>['custom-x'],
      logic: FlowLogic.and,
    ));
    expect(
      and.any((CompileIssue i) =>
          i.code == 'policy_ruleset_missing_logic' &&
          i.message.contains('匹配范围会扩大')),
      isTrue,
      reason: and.map((CompileIssue i) => i.message).join('\n'),
    );

    final List<CompileIssue> inverted = issuesFor(FlowClass(
      id: 'cls-x',
      name: 'X',
      domainSuffixes: const <String>['example.com'],
      ruleSetTags: const <String>['custom-x'],
      invert: true,
    ));
    expect(
      inverted.any((CompileIssue i) =>
          i.code == 'policy_ruleset_missing_logic' &&
          i.message.contains('取反分类')),
      isTrue,
    );

    final Map<String, dynamic> config = compileConfig(
      withClass(FlowClass(
        id: 'cls-x',
        name: 'X',
        ruleSetTags: const <String>['custom-x'],
        invert: true,
      )),
      <ProxyNode>[_node('n1', 'HK 01')],
    );
    final List<dynamic> rules =
        ((config['route'] as Map)['rules'] as List<dynamic>);
    expect(
      rules
          .any((dynamic r) => r is Map && r['invert'] == true && r.length <= 3),
      isFalse,
    );
  });

  test('模板预览差异按实际落地结果：保留项不误报、同 id 变化要报', () {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    final RoutingProfile current = engine.profile.copyWith(
      policies: <FlowPolicy>[
        FlowPolicy(
          id: 'pol-mine',
          name: '我的规则',
          flowClass: FlowClass(
            id: 'cls-mine',
            name: '我的规则',
            ruleSetTags: const <String>['custom-mine'],
          ),
          poolId: engine.profile.finalPoolId,
        ),
        ...engine.profile.policies,
      ],
      ruleSets: <RuleSetRef>[
        ...engine.profile.ruleSets,
        RuleSetRef(
          tag: 'custom-mine',
          url: 'https://example.com/mine.srs',
          sourceId: 'custom-single',
          displayName: '我的集',
        ),
      ],
    );
    engine.applyProfile(current);
    final RoutingProfile? landed = engine.previewPresetProfile('preset-daily');
    expect(landed, isNotNull);
    expect(
      landed!.policies.any((FlowPolicy p) => p.id == 'pol-mine'),
      isTrue,
    );
    final List<String> diff =
        profileDiffLines(engine.profile, landed, actualTarget: true);
    expect(diff.any((String l) => l.contains('移除策略「我的规则」')), isFalse,
        reason: diff.join('\n'));
    expect(diff.any((String l) => l.contains('custom-mine')), isFalse,
        reason: diff.join('\n'));
    expect(engine.profile.id, current.id);

    final RoutingProfile edited = landed.copyWith(
      policies: landed.policies
          .map((FlowPolicy p) => p.id == 'policy-cn'
              ? p.copyWith(
                  flowClass: p.flowClass.copyWith(
                    domainSuffixes: const <String>['example.cn'],
                  ),
                )
              : p)
          .toList(),
      pools: landed.pools
          .map((ExitPool p) => p.id == landed.finalPoolId
              ? p.copyWith(selectorType: SelectorType.manual)
              : p)
          .toList(),
      tunEnabled: !landed.tunEnabled,
    );
    final List<String> editDiff =
        profileDiffLines(landed, edited, actualTarget: true);
    expect(
      editDiff.any((String l) => l.contains('条件/出口变化')),
      isTrue,
      reason: editDiff.join('\n'),
    );
    expect(editDiff.any((String l) => l.contains('成员/模式变化')), isTrue);
    expect(editDiff.any((String l) => l.contains('TUN 模式')), isTrue);
  });

  test('删除自定义规则集不留全匹配策略', () {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    engine.applyProfile(_profile(
      finalPoolId: 'pool-main',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool-main',
          name: 'Proxy',
          nodeIds: const <String>['n1'],
        ),
      ],
      policies: <FlowPolicy>[
        FlowPolicy(
          id: 'pol-handmade',
          name: '手写规则',
          flowClass: FlowClass(
            id: 'cls-hand',
            name: '手写规则',
            ruleSetTags: const <String>['custom-x'],
          ),
          poolId: 'pool-main',
        ),
        FlowPolicy(
          id: 'pol-mixed',
          name: '混合规则',
          flowClass: FlowClass(
            id: 'cls-mixed',
            name: '混合规则',
            domainSuffixes: const <String>['example.com'],
            ruleSetTags: const <String>['custom-x'],
          ),
          poolId: 'pool-main',
        ),
      ],
      ruleSets: <RuleSetRef>[
        RuleSetRef(
          tag: 'custom-x',
          url: 'https://example.com/x.srs',
          sourceId: 'custom-single',
          displayName: 'X 集',
        ),
      ],
    ));
    engine.deleteRuleSet('custom-x');
    expect(
      engine.profile.policies.any((FlowPolicy p) => p.id == 'pol-handmade'),
      isFalse,
    );
    final FlowPolicy mixed = engine.profile.policies
        .firstWhere((FlowPolicy p) => p.id == 'pol-mixed');
    expect(mixed.flowClass.ruleSetTags, isEmpty);
    expect(mixed.flowClass.isCatchAll, isFalse);
    expect(
      engine.profile.policies
          .any((FlowPolicy p) => p.flowClass.isCatchAll && p.enabled),
      isFalse,
    );
  });

  test('手动故障文案不承诺全池最快', () {
    for (final String path in <String>[
      'lib/ui/widgets/manual_failover_switch.dart',
      'lib/ui/widgets/pool_editor_sheet.dart',
      'lib/ui/pages/settings_page.dart',
      'lib/ui/pages/dashboard_page.dart',
    ]) {
      final String src = _src(path);
      expect(src, isNot(contains('最快可用节点')), reason: path);
      expect(src, isNot(contains('分担流量')), reason: path);
      expect(src, isNot(contains('粘住第一个能用的')), reason: path);
    }
    expect(
      _src('lib/ui/widgets/manual_failover_switch.dart'),
      contains('同池候选中验证'),
    );
  });

  test('首页/通知出口标签同源：空池不报直连、手动未选报首成员', () {
    final AppController app = AppController();
    app.replaceState(StoredState(
      subscriptions: <Subscription>[
        Subscription(
          id: 's1',
          name: '机场',
          url: 'https://example.com/sub',
          nodes: <ProxyNode>[_node('n1', 'HK 01'), _node('n2', 'JP 01')],
        ),
      ],
      activeProfile: _profile(
        finalPoolId: 'pool-main',
        pools: <ExitPool>[
          ExitPool(
            id: 'pool-main',
            name: 'Proxy',
            nodeIds: const <String>['n1', 'n2'],
            selectorType: SelectorType.manual,
          ),
        ],
        policies: <FlowPolicy>[
          FlowPolicy(
            id: 'pol-all',
            name: '全部',
            flowClass: FlowClass(id: 'cls-all', name: '全部'),
            poolId: 'pool-main',
          ),
        ],
      ),
    ));
    final EngineController engine =
        EngineController(app: app, store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    expect(engine.notificationExitLabel, 'HK 01');
    expect(
      engine.currentExitOf(engine.primaryPool!).node?.name,
      engine.notificationExitLabel,
    );

    engine.applyProfile(_profile(
      finalPoolId: 'pool-empty',
      pools: <ExitPool>[ExitPool(id: 'pool-empty', name: '空池')],
      policies: <FlowPolicy>[
        FlowPolicy(
          id: 'pol-all',
          name: '全部',
          flowClass: FlowClass(id: 'cls-all', name: '全部'),
          poolId: 'pool-empty',
        ),
      ],
    ));
    expect(engine.notificationExitLabel, contains('暂无可用出口'));
    expect(engine.notificationExitLabel, isNot('直连'));

    engine.applyProfile(directProfile());
    expect(engine.notificationExitLabel, '直连');
  });

  test('洞察目的地出口/策略头分开，会话错误后重连清旧累计', () {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    addTearDown(engine.dispose);
    KernelConnectionEvent ev({
      int type = 0,
      String domain = '',
      String destination = '203.0.113.8:443',
      int up = 100,
      int down = 900,
    }) =>
        KernelConnectionEvent(
          type: type,
          id: 'c1',
          uplinkDelta: up,
          downlinkDelta: down,
          outbound: 'HK 01',
          outboundType: 'selector',
          rule: '',
          domain: domain,
          destination: destination,
          network: 'tcp',
          chain: const <String>['HK 01', 'AI池'],
        );

    engine.debugIngestKernelEvent(
        KernelConnectionsEvent(<KernelConnectionEvent>[ev()]));
    engine
        .debugIngestKernelEvent(KernelConnectionsEvent(<KernelConnectionEvent>[
      ev(domain: 'video.example.com', up: 0, down: 500),
    ]));
    expect(engine.sessionDestinations, hasLength(1));
    final SessionDestination dest = engine.sessionDestinations.single;
    expect(dest.host, 'video.example.com');
    expect(dest.totalBytes, 1500);
    expect(dest.connections, 1);
    expect(dest.outbounds, <String>['HK 01']);
    expect(dest.routeOutbounds, <String>['AI池']);

    engine.debugIngestKernelEvent(
        const KernelStateEvent(KernelState.error, 'boom'));
    engine.debugIngestKernelEvent(
        const KernelStateEvent(KernelState.running, null));
    expect(engine.sessionDestinations, isEmpty);
  });
}
