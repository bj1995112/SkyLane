import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/data/app_controller.dart';

ProxyNode _node(String id) => ProxyNode(
      id: id,
      name: id,
      protocol: ProxyProtocol.vless,
      server: 'example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
    );

FlowPolicy _policy(
  String id,
  String poolId, {
  SelectorType selector = SelectorType.auto,
  String? fallbackPoolId,
  bool fallbackDirect = false,
}) =>
    FlowPolicy(
      id: id,
      name: id,
      flowClass: FlowClass(
        id: 'c-$id',
        name: id,
        domainSuffixes: <String>['$id.example'],
      ),
      poolId: poolId,
      selectorType: selector,
      fallbackPoolId: fallbackPoolId,
      fallbackDirect: fallbackDirect,
    );

void main() {
  test('subscription auto-update due logic', () {
    final AppController c = AppController();
    final DateTime now = DateTime(2026, 12, 28, 12);
    Subscription sub(int hours, DateTime? last) => Subscription(
          id: 's$hours-$last',
          name: 's',
          url: 'https://example.com/sub',
          updateIntervalHours: hours,
          lastUpdatedAt: last,
        );
    expect(c.isAutoUpdateDue(sub(6, null), now: now), isTrue);
    expect(
        c.isAutoUpdateDue(sub(6, now.subtract(const Duration(hours: 7))),
            now: now),
        isTrue);
    expect(
        c.isAutoUpdateDue(sub(6, now.subtract(const Duration(hours: 1))),
            now: now),
        isFalse);
    expect(c.isAutoUpdateDue(sub(0, null), now: now), isFalse);
    c.dispose();
  });

  test('per-policy fallback when pool empty, global untouched', () {
    final RoutingProfile profile = RoutingProfile(
      id: 'p',
      name: 'p',
      pools: <ExitPool>[
        ExitPool(id: 'empty', name: 'EmptyPool'),
        ExitPool(id: 'good', name: 'GoodPool', nodeIds: <String>['n1']),
      ],
      policies: <FlowPolicy>[
        _policy('a', 'empty', fallbackDirect: true),
        _policy('b', 'empty', fallbackPoolId: 'good'),
      ],
      finalPoolId: 'good',
    );
    final Map<String, dynamic> config =
        compileConfig(profile, <ProxyNode>[_node('n1')]);
    final List<dynamic> rules =
        (config['route'] as Map<String, dynamic>)['rules'] as List<dynamic>;
    final Map<String, String> bySuffix = <String, String>{
      for (final dynamic r in rules)
        if (r is Map && r['domain_suffix'] is List)
          (r['domain_suffix'] as List).first.toString():
              r['outbound'].toString(),
    };
    expect(bySuffix['a.example'], 'direct');
    expect(bySuffix['b.example'], 'GoodPool');
    expect((config['route'] as Map)['final'], 'GoodPool');
  });

  test('policy selector isolation clones group, pool unchanged', () {
    // v2 one-rule-one-pool: the legacy per-rule selector no
    // longer clones a compiler group at compile time. Profile
    // entry migration folds each rule's legacy mode into its
    // own dedicated pool cloned from the shared template, and
    // the compiler then emits one group per dedicated pool.
    final RoutingProfile legacy = RoutingProfile(
      id: 'p',
      name: 'p',
      pools: <ExitPool>[
        ExitPool(
          id: 'pool',
          name: 'SharedPool',
          nodeIds: <String>['n1', 'n2'],
          selectorType: SelectorType.auto,
        ),
      ],
      policies: <FlowPolicy>[
        _policy('a', 'pool', selector: SelectorType.failover),
        _policy('b', 'pool'),
      ],
      finalPoolId: 'pool',
    );
    final RoutingProfile profile = migrateProfileSimpleGroups(legacy);
    // Template pool untouched; each rule owns a dedicated
    // clone carrying its legacy mode, rule shape normalised.
    final ExitPool template = profile.poolById('pool')!;
    expect(template.selectorType, SelectorType.auto);
    expect(template.generatedByRule, isFalse);
    final FlowPolicy a = profile.policies.firstWhere((p) => p.id == 'a');
    final FlowPolicy b = profile.policies.firstWhere((p) => p.id == 'b');
    expect(a.poolId, isNot('pool'));
    expect(b.poolId, isNot('pool'));
    expect(a.poolId, isNot(b.poolId), reason: 'one rule, one pool');
    expect(a.selectorType, SelectorType.auto);
    expect(b.selectorType, SelectorType.auto);
    final ExitPool aPool = profile.poolById(a.poolId!)!;
    final ExitPool bPool = profile.poolById(b.poolId!)!;
    expect(aPool.generatedByRule, isTrue);
    expect(aPool.originPoolId, 'pool');
    expect(aPool.selectorType, SelectorType.failover,
        reason: 'legacy failover folded into the dedicated clone');
    expect(bPool.generatedByRule, isTrue);
    expect(bPool.selectorType, SelectorType.auto);
    expect(aPool.nodeIds, <String>['n1', 'n2']);
    expect(bPool.nodeIds, <String>['n1', 'n2']);

    final Map<String, dynamic> config =
        compileConfig(profile, <ProxyNode>[_node('n1'), _node('n2')]);
    final List<dynamic> outbounds = config['outbounds'] as List<dynamic>;
    final List<dynamic> rules =
        (config['route'] as Map<String, dynamic>)['rules'] as List<dynamic>;
    String outboundOf(String suffix) => rules
        .whereType<Map>()
        .firstWhere((r) =>
            r['domain_suffix'] is List &&
            (r['domain_suffix'] as List).contains(suffix))['outbound']
        .toString();
    // Neither rule routes via the shared template group any
    // more; the template remains only as the final exit.
    expect(outboundOf('a.example'), aPool.name);
    expect(outboundOf('b.example'), bPool.name);
    expect(outboundOf('a.example'), isNot('SharedPool'));
    expect(outboundOf('b.example'), isNot('SharedPool'));
    expect((config['route'] as Map)['final'], 'SharedPool');
    final Map aGroup = outbounds
        .whereType<Map>()
        .firstWhere((o) => o['tag'] == outboundOf('a.example'));
    expect(aGroup['type'], 'urltest');
    expect(aGroup['interval'], '120s'); // failover check interval (recommended)
    final Map bGroup = outbounds
        .whereType<Map>()
        .firstWhere((o) => o['tag'] == outboundOf('b.example'));
    expect(bGroup['type'], 'urltest');
    expect(bGroup['interval'], '15m'); // auto interval, isolated from a
  });
}
